import { WalletBalances } from '../models/types';
import { WalletRepository } from '../repositories/wallet.repository';
import { AppError } from '../utils/app-error';

export class WalletService {
  private readonly walletRepository = new WalletRepository();

  async getWallet(userId: string): Promise<WalletBalances> {
    const wallet = await this.walletRepository.findByUserId(userId);
    if (!wallet) {
      throw new AppError(404, 'NOT_FOUND', 'Wallet not found');
    }
    return wallet;
  }

  async convertToOffline(userId: string, amount: number): Promise<WalletBalances> {
    return this.walletRepository.convertToOffline(userId, amount);
  }
}
