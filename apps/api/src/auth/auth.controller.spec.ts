import { HttpException, HttpStatus, ServiceUnavailableException } from '@nestjs/common';
import type { Request } from 'express';
import { AuthController } from './auth.controller';
import { AuthService } from './auth.service';
import { RedisService } from '../redis/redis.service';

describe('AuthController authentication abuse protection', () => {
  const auth = { login: jest.fn(), register: jest.fn() };
  const redis = { allowAuthLogin: jest.fn(), allowAuthRegistration: jest.fn() };
  let controller: AuthController;

  const request = (ip = '203.0.113.10') => ({
    ip,
    socket: { remoteAddress: '203.0.113.11' },
  }) as unknown as Request;

  beforeEach(() => {
    jest.clearAllMocks();
    redis.allowAuthLogin.mockResolvedValue(true);
    redis.allowAuthRegistration.mockResolvedValue(true);
    auth.register.mockResolvedValue({ user: { id: 'user-1' } });
    auth.login.mockResolvedValue({ accessToken: 'access-token' });
    controller = new AuthController(auth as unknown as AuthService, redis as unknown as RedisService);
  });

  it('checks the shared IP limiter before creating an account', async () => {
    const dto = { username: 'chat_user' };
    await expect(controller.register(dto as never, request())).resolves.toEqual({ user: { id: 'user-1' } });
    expect(redis.allowAuthRegistration).toHaveBeenCalledWith('203.0.113.10');
    expect(auth.register).toHaveBeenCalledWith(dto);
  });

  it('rejects registration before password hashing when the shared limit is reached', async () => {
    redis.allowAuthRegistration.mockResolvedValue(false);
    await expect(controller.register({ username: 'chat_user' } as never, request()))
      .rejects.toMatchObject({ status: HttpStatus.TOO_MANY_REQUESTS });
    expect(auth.register).not.toHaveBeenCalled();
  });

  it('fails closed when shared registration protection is unavailable', async () => {
    redis.allowAuthRegistration.mockRejectedValue(new Error('Redis unavailable'));
    await expect(controller.register({ username: 'chat_user' } as never, request()))
      .rejects.toBeInstanceOf(ServiceUnavailableException);
    expect(auth.register).not.toHaveBeenCalled();
  });

  it('checks the shared identifier/IP limiter before authenticating', async () => {
    const dto = { identifier: 'Chat_User', password: 'password', installationId: 'installation' };
    await expect(controller.login(dto as never, request())).resolves.toEqual({ accessToken: 'access-token' });
    expect(redis.allowAuthLogin).toHaveBeenCalledWith('Chat_User', '203.0.113.10');
    expect(auth.login).toHaveBeenCalledWith(dto);
  });

  it('rejects a blocked login before password verification', async () => {
    redis.allowAuthLogin.mockResolvedValue(false);
    await expect(controller.login({ identifier: 'chat_user' } as never, request()))
      .rejects.toMatchObject({ status: HttpStatus.TOO_MANY_REQUESTS });
    expect(auth.login).not.toHaveBeenCalled();
  });

  it('fails closed when shared login protection is unavailable', async () => {
    redis.allowAuthLogin.mockRejectedValue(new Error('Redis unavailable'));
    await expect(controller.login({ identifier: 'chat_user' } as never, request()))
      .rejects.toBeInstanceOf(ServiceUnavailableException);
    expect(auth.login).not.toHaveBeenCalled();
  });

  it('uses the socket address when the framework IP is unavailable', async () => {
    await controller.login({ identifier: 'chat_user' } as never, request(''));
    expect(redis.allowAuthLogin).toHaveBeenCalledWith('chat_user', '203.0.113.11');
  });
});