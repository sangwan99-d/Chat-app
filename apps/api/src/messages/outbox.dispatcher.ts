import { Injectable, Logger, OnModuleDestroy, OnModuleInit } from '@nestjs/common';
import { PrismaService } from '../database/prisma.service';
import { RealtimeGateway } from '../realtime/realtime.gateway';

@Injectable()
export class OutboxDispatcher implements OnModuleInit, OnModuleDestroy {
  private readonly logger = new Logger(OutboxDispatcher.name);
  private timer?: NodeJS.Timeout;
  private running = false;
  private nextPollAt = 0;
  private consecutiveFailures = 0;

  constructor(
    private readonly prisma: PrismaService,
    private readonly realtime: RealtimeGateway,
  ) {}

  onModuleInit() {
    this.timer = setInterval(() => { void this.dispatchPending(); }, 1_000);
    this.timer.unref?.();
    void this.dispatchPending();
  }

  onModuleDestroy() {
    if (this.timer) clearInterval(this.timer);
  }

  async dispatchPending() {
    if (this.running || Date.now() < this.nextPollAt) return;
    this.running = true;
    try {
      const now = new Date();
      const events = await this.prisma.outboxEvent.findMany({
        where: { processedAt: null, nextAttemptAt: { lte: now } },
        orderBy: { createdAt: 'asc' },
        take: 50,
      });
      this.consecutiveFailures = 0;
      this.nextPollAt = 0;
      for (const event of events) {
        const claim = await this.prisma.outboxEvent.updateMany({
          where: { id: event.id, processedAt: null, attempts: event.attempts, nextAttemptAt: { lte: now } },
          data: { attempts: { increment: 1 }, nextAttemptAt: new Date(now.getTime() + 30_000) },
        });
        if (claim.count !== 1) continue;
        try {
          const payload = event.payload as Record<string, unknown>;
          let published = true;
          if (event.eventType === 'message:new') {
            published = this.realtime.publishMessage(event.aggregateId, payload);
          } else if (event.eventType === 'message:receipt') {
            published = this.realtime.publishReceipt(event.aggregateId, payload);
          } else if (event.eventType === 'message:edited') {
            published = this.realtime.publishMessageEdited(event.aggregateId, payload);
          } else if (event.eventType === 'message:deleted') {
            published = this.realtime.publishMessageDeleted(event.aggregateId, payload);
          } else if (event.eventType === 'message:reaction') {
            published = this.realtime.publishReaction(event.aggregateId, payload);
          } else if (event.eventType === 'message:pinned') {
            published = this.realtime.publishPinned(event.aggregateId, payload);
          } else {
            throw new Error(`Unsupported outbox event type: ${event.eventType}`);
          }
          if (!published) throw new Error('Socket.IO server is unavailable');
          // Fence the acknowledgement to this exact lease generation. If the
          // lease expired and another worker reclaimed the event, this worker
          // must not acknowledge the newer worker's in-flight delivery.
          await this.prisma.outboxEvent.updateMany({
            where: { id: event.id, processedAt: null, attempts: event.attempts + 1 },
            data: { processedAt: new Date() },
          });
        } catch (error) {
          const delayMs = Math.min(30_000 * (2 ** Math.min(event.attempts, 6)), 30 * 60_000);
          await this.prisma.outboxEvent.updateMany({
            // A stale worker must not move the retry time for a newer claim.
            where: { id: event.id, processedAt: null, attempts: event.attempts + 1 },
            data: { nextAttemptAt: new Date(Date.now() + delayMs) },
          });
          this.logger.error(`Outbox event ${event.id} dispatch failed`, error instanceof Error ? error.stack : String(error));
        }
      }
    } catch (error) {
      this.consecutiveFailures += 1;
      const backoffMs = Math.min(1_000 * (2 ** Math.min(this.consecutiveFailures, 5)), 30_000);
      this.nextPollAt = Date.now() + backoffMs;
      this.logger.error(`Outbox polling failed; retrying in ${backoffMs}ms`, error instanceof Error ? error.stack : String(error));
    } finally {
      this.running = false;
    }
  }
}
