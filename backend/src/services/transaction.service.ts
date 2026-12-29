import { UserRepository } from '../repositories/user.repository';
import { AppError } from '../utils/app-error';
import { OfflineSyncTransactionInput, TransactionRepository } from '../repositories/transaction.repository';

export type CreateTransactionPayload = {
  senderUserId: string;
  receiverUserId: string;
  amount: number;
  requestId?: string;
};

export class TransactionService {
  private readonly userRepository = new UserRepository();
  private readonly transactionRepository = new TransactionRepository();

  async listTransactions(userId: string) {
    return this.transactionRepository.findByUserId(userId);
  }

  async createTransaction(payload: CreateTransactionPayload) {
    if (payload.senderUserId === payload.receiverUserId) {
      throw new AppError(400, 'SELF_PAYMENT', 'Sender and receiver cannot be the same user');
    }

    const receiver = await this.userRepository.findById(payload.receiverUserId);
    if (!receiver) {
      throw new AppError(404, 'RECEIVER_NOT_FOUND', 'Receiver user not found');
    }

    return this.transactionRepository.createOnlineTransfer(payload);
  }

  async syncTransactions(params: {
    currentUserId: string;
    transactions: OfflineSyncTransactionInput[];
  }) {
    return this.transactionRepository.syncOfflineTransactions(params);
  }
}
