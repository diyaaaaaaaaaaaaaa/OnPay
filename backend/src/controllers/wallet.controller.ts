import { Response } from 'express';
import { z } from 'zod';
import { AuthenticatedRequest } from '../middleware/auth.middleware';
import { WalletService } from '../services/wallet.service';

const walletService = new WalletService();

const convertSchema = z.object({ amount: z.number().int().positive().safe() });

export class WalletController {
  async getWallet(req: AuthenticatedRequest, res: Response) {
    const userId = req.auth?.userId;
    if (!userId) {
      return res.status(401).json({ message: 'Unauthorized' });
    }

    const wallet = await walletService.getWallet(userId);
    return res.status(200).json({
      online_balance: wallet.onlineBalance,
      offline_balance: wallet.offlineBalance,
    });
  }

  async convertToOffline(req: AuthenticatedRequest, res: Response) {
    const userId = req.auth?.userId;
    if (!userId) return res.status(401).json({ message: 'Unauthorized' });

    const payload = convertSchema.parse(req.body);
    const wallet = await walletService.convertToOffline(userId, payload.amount);
    return res.status(200).json({
      online_balance: wallet.onlineBalance,
      offline_balance: wallet.offlineBalance,
    });
  }
}
