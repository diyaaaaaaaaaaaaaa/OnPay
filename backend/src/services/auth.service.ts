import { UserRepository } from '../repositories/user.repository';
import { hashPassword, verifyPassword } from '../utils/password';
import { signAuthToken } from '../utils/jwt';
import { AppError } from '../utils/app-error';

export type RegisterPayload = {
  name: string;
  phone: string;
  password: string;
};

export type LoginPayload = {
  phone: string;
  password: string;
};

// The removed demo-session endpoint gave accounts passwords that can be worked out from the
// phone number, so passwords with this prefix are never accepted.
const DEMO_PASSWORD_PREFIX = 'demo_';

export class AuthService {
  private readonly userRepository = new UserRepository();

  async register(payload: RegisterPayload) {
    if (payload.password.startsWith(DEMO_PASSWORD_PREFIX)) {
      throw new AppError(400, 'INVALID_REQUEST', `Password cannot start with "${DEMO_PASSWORD_PREFIX}"`);
    }

    const existingUser = await this.userRepository.findByPhone(payload.phone);
    if (existingUser) {
      throw new AppError(409, 'PHONE_TAKEN', 'An account with this phone already exists');
    }

    const user = await this.userRepository.createWithWallet({
      name: payload.name,
      phone: payload.phone,
      passwordHash: hashPassword(payload.password),
    });

    return {
      user,
      token: signAuthToken({
        sub: user.id,
        phone: user.phone,
      }),
    };
  }

  async login(payload: LoginPayload) {
    const user = await this.userRepository.findByPhone(payload.phone);

    if (
      !user ||
      payload.password.startsWith(DEMO_PASSWORD_PREFIX) ||
      !verifyPassword(payload.password, user.passwordHash)
    ) {
      // 400, not 401: 401 tells the app that its session expired.
      throw new AppError(400, 'INVALID_LOGIN', 'Invalid phone or password');
    }

    return {
      user: {
        id: user.id,
        name: user.name,
        phone: user.phone,
        publicKey: user.publicKey,
      },
      token: signAuthToken({
        sub: user.id,
        phone: user.phone,
      }),
    };
  }

  async registerKey(params: { userId: string; publicKey: string }) {
    return this.userRepository.updatePublicKey(params);
  }
}
