import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/wallet_provider.dart';
import '../services/sync_service.dart';
import '../utils/money.dart';

class ConvertScreen extends ConsumerStatefulWidget {
  const ConvertScreen({super.key});

  @override
  ConsumerState<ConvertScreen> createState() => _ConvertScreenState();
}

class _ConvertScreenState extends ConsumerState<ConvertScreen> {
  final _amountController = TextEditingController(text: '100');

  bool _converting = false;

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  Future<void> _convert() async {
    if (_converting) return;

    final messenger = ScaffoldMessenger.of(context);
    final amount = parseRupeesToPaise(_amountController.text) ?? 0;
    if (amount <= 0) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Enter a valid amount in rupees.')),
      );
      return;
    }

    setState(() {
      _converting = true;
    });
    final problem =
        await ref.read(syncServiceProvider).convertToOffline(amount);
    if (!mounted) return;
    setState(() {
      _converting = false;
    });
    messenger.showSnackBar(
      SnackBar(
        content: Text(problem ??
            'Converted ${formatPaise(amount)} from online to offline balance.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final availableOnline = ref.watch(availableOnlineProvider);
    final spendable = ref.watch(spendableOfflineProvider);

    return Scaffold(
      backgroundColor: const Color(0xFFFAFAF7),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            _ConvertHeader(onBack: () => Navigator.of(context).pop()),
            const SizedBox(height: 14),
            const _InfoCard(),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _BalanceTile(
                    title: 'Online balance',
                    value: formatPaise(availableOnline),
                    icon: Icons.cloud_done_rounded,
                    color: const Color(0xFF007A52),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _BalanceTile(
                    title: 'Offline balance',
                    value: formatPaise(spendable),
                    icon: Icons.offline_bolt_rounded,
                    color: const Color(0xFF7347D9),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: const Color(0xFFEEF1EA)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Convert amount',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: const Color(0xFF0A2E20),
                          fontWeight: FontWeight.w900,
                        ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Move value from online balance into offline spending power.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: const Color(0xFF687A72),
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _amountController,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Amount in rupees',
                      prefixText: 'Rs. ',
                      helperText: 'Example: enter 100 to move Rs. 100.00',
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _converting ? null : _convert,
                      icon: const Icon(Icons.swap_horiz_rounded),
                      label: Text(
                        _converting
                            ? 'Converting...'
                            : 'Convert to Offline Balance',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConvertHeader extends StatelessWidget {
  const _ConvertHeader({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF163B28), Color(0xFF007A52)],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back_rounded),
            color: Colors.white,
            style: IconButton.styleFrom(
              backgroundColor: Colors.white.withOpacity(0.12),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Convert Balance',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                      ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Get money ready for QR payments',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: const Color(0xFFBFF7D8),
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ],
            ),
          ),
          Container(
            width: 42,
            height: 42,
            decoration: const BoxDecoration(
              color: Color(0xFFC7FF18),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.offline_bolt_rounded, color: Colors.black),
          ),
        ],
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFA9ECE4),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: const Color(0xFF075A3D),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(Icons.add_card_rounded, color: Color(0xFFC7FF18)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Offline balance is what you can pay with a QR code when there is no connection. Converting needs a connection.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: const Color(0xFF073B2A),
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BalanceTile extends StatelessWidget {
  const _BalanceTile({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
  });

  final String title;
  final String value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: color.withOpacity(0.16)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: color.withOpacity(0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: color),
          ),
          const SizedBox(height: 12),
          Text(
            title,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: const Color(0xFF0A2E20),
                  fontWeight: FontWeight.w900,
                ),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: const Color(0xFF0A2E20),
                    fontWeight: FontWeight.w900,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

