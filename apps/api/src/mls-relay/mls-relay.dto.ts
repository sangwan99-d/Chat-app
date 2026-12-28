import {
  IsIn, IsInt, IsString, IsUUID, Length, Matches, Max, Min,
  ValidationArguments, ValidationOptions, ValidatorConstraint,
  ValidatorConstraintInterface, registerDecorator,
} from 'class-validator';
import { IsCanonicalBase64 } from '../security/canonical-base64.validator';

@ValidatorConstraint({ name: 'maxDecodedBase64Bytes', async: false })
class MaxDecodedBase64BytesConstraint implements ValidatorConstraintInterface {
  validate(value: unknown, args: ValidationArguments): boolean {
    if (typeof value !== 'string') return false;
    const maxBytes = args.constraints[0] as number;
    return Buffer.from(value, 'base64').length <= maxBytes;
  }
  defaultMessage(args: ValidationArguments): string {
    return `${args.property} must not exceed ${args.constraints[0]} decoded bytes.`;
  }
}

function MaxDecodedBase64Bytes(maxBytes: number, options?: ValidationOptions): PropertyDecorator {
  return (target: object, propertyName: string | symbol) => registerDecorator({
    name: 'maxDecodedBase64Bytes', target: target.constructor,
    propertyName: propertyName.toString(), constraints: [maxBytes], options,
    validator: MaxDecodedBase64BytesConstraint,
  });
}

export class PublishMlsRelayEventDto {
  @IsUUID()
  senderDeviceId!: string;

  @IsString()
  @Length(8, 64)
  @Matches(/^[A-Za-z0-9_-]+$/)
  clientEventId!: string;

  @IsIn(['WELCOME', 'COMMIT'])
  eventType!: 'WELCOME' | 'COMMIT';

  @IsInt()
  @Min(0)
  @Max(2_147_483_647)
  epoch!: number;

  @IsString()
  @Matches(/^[a-f0-9]{64}$/)
  payloadSha256!: string;

  @IsString()
  @IsCanonicalBase64()
  @Length(4, 349_528)
  @MaxDecodedBase64Bytes(256 * 1024)
  payload!: string;
}
