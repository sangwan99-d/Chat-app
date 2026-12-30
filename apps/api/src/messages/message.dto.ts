import { IsIn, IsOptional, IsString, IsUUID, Length, Matches } from 'class-validator';

export class SendMessageDto {
  @IsString()
  @Length(8, 64)
  @Matches(/^[A-Za-z0-9_-]+$/)
  clientMessageId!: string;

  @IsIn(['TEXT', 'FILE'])
  kind: 'TEXT' | 'FILE' = 'TEXT';

  @IsString()
  @Length(1, 4000)
  @Matches(/\S/, { message: 'content must contain a non-whitespace character' })
  content!: string;

  @IsOptional()
  @IsUUID()
  replyToMessageId?: string;
}

export class UpdateMessageDto {
  @IsString()
  @Length(1, 4000)
  @Matches(/\S/, { message: 'content must contain a non-whitespace character' })
  content!: string;
}

export class SearchMessagesDto {
  @IsString()
  @Length(2, 80)
  @Matches(/\S/, { message: 'query must contain a non-whitespace character' })
  query!: string;
}
