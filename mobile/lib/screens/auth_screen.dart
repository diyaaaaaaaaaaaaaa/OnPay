import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/auth_controller_provider.dart';
import '../providers/auth_provider.dart';

class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key});

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final _loginPhone = TextEditingController();
  final _loginPassword = TextEditingController();
  final _registerName = TextEditingController();
  final _registerPhone = TextEditingController();
  final _registerPassword = TextEditingController();

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    _loginPhone.dispose();
    _loginPassword.dispose();
    _registerName.dispose();
    _registerPhone.dispose();
    _registerPassword.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<void>>(authControllerProvider, (previous, next) {
      if (next.hasError && mounted) {
        final message = authErrorMessage(next.error!);

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      }
    });

    final state = ref.watch(authControllerProvider);
    final isLoading = state.isLoading;

    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              const SizedBox(height: 12),
              Text(
                'Offline Wallet',
                style: Theme.of(context)
                    .textTheme
                    .headlineMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              const Text('Phase 1 + Phase 2 foundation app'),
              const SizedBox(height: 24),
              TabBar(
                controller: _tabController,
                tabs: const [
                  Tab(text: 'Login'),
                  Tab(text: 'Register'),
                ],
              ),
              const SizedBox(height: 16),
              Expanded(
                child: TabBarView(
                  controller: _tabController,
                  children: [
                    _AuthForm(
                      children: [
                        TextField(
                          controller: _loginPhone,
                          decoration: const InputDecoration(labelText: 'Phone'),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _loginPassword,
                          decoration:
                              const InputDecoration(labelText: 'Password'),
                          obscureText: true,
                        ),
                        const SizedBox(height: 20),
                        FilledButton(
                          onPressed: isLoading
                              ? null
                              : () async {
                                  if (!_isValidPhone(_loginPhone.text.trim()) ||
                                      _loginPassword.text.length < 6) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                            'Enter a valid phone number and password (min 6 chars).'),
                                      ),
                                    );
                                    return;
                                  }

                                  await ref
                                      .read(authControllerProvider.notifier)
                                      .login(
                                        phone: _loginPhone.text.trim(),
                                        password: _loginPassword.text,
                                      );
                                },
                          child: Text(isLoading ? 'Please wait...' : 'Login'),
                        ),
                      ],
                    ),
                    _AuthForm(
                      children: [
                        TextField(
                          controller: _registerName,
                          decoration: const InputDecoration(labelText: 'Name'),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _registerPhone,
                          decoration: const InputDecoration(labelText: 'Phone'),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _registerPassword,
                          decoration:
                              const InputDecoration(labelText: 'Password'),
                          obscureText: true,
                        ),
                        const SizedBox(height: 20),
                        FilledButton(
                          onPressed: isLoading
                              ? null
                              : () async {
                                  if (_registerName.text.trim().isEmpty ||
                                      !_isValidPhone(
                                          _registerPhone.text.trim()) ||
                                      _registerPassword.text.length < 6) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                            'Enter name, valid phone number, and password (min 6 chars).'),
                                      ),
                                    );
                                    return;
                                  }

                                  await ref
                                      .read(authControllerProvider.notifier)
                                      .register(
                                        name: _registerName.text.trim(),
                                        phone: _registerPhone.text.trim(),
                                        password: _registerPassword.text,
                                      );
                                },
                          child: Text(
                              isLoading ? 'Please wait...' : 'Create Account'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _isValidPhone(String value) {
    return RegExp(r'^\d{10,15}$').hasMatch(value);
  }
}

class _AuthForm extends StatelessWidget {
  const _AuthForm({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

/// Shown from the "session expired" banner. The phone number is fixed, so only
/// the account already on this phone can log in.
class LoginAgainScreen extends ConsumerStatefulWidget {
  const LoginAgainScreen({super.key});

  @override
  ConsumerState<LoginAgainScreen> createState() => _LoginAgainScreenState();
}

class _LoginAgainScreenState extends ConsumerState<LoginAgainScreen> {
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _login(String phone) async {
    final messenger = ScaffoldMessenger.of(context);
    if (_password.text.length < 6) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Enter your password (min 6 chars).')),
      );
      return;
    }

    await ref
        .read(authControllerProvider.notifier)
        .login(phone: phone, password: _password.text);
    if (!mounted) return;

    final error = ref.read(authControllerProvider).error;
    if (error != null) {
      messenger.showSnackBar(
        SnackBar(content: Text(authErrorMessage(error))),
      );
    } else if (ref.read(authSessionProvider)?.token.isNotEmpty ?? false) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final phone = ref.watch(authSessionProvider)?.phone ?? '';
    final isLoading = ref.watch(authControllerProvider).isLoading;

    return Scaffold(
      appBar: AppBar(title: const Text('Log in again')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: _AuthForm(
          children: [
            Text('Account: $phone'),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              decoration: const InputDecoration(labelText: 'Password'),
              obscureText: true,
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: isLoading ? null : () => _login(phone),
              child: Text(isLoading ? 'Please wait...' : 'Log in'),
            ),
          ],
        ),
      ),
    );
  }
}
