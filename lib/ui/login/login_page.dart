import 'package:flutter/material.dart';

import '../../auth/auth_repository.dart';
import '../device/device_registration_page.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({
    super.key,
    required this.authRepository,
    required this.statusPageBuilder,
  });

  final AuthRepository authRepository;
  final WidgetBuilder statusPageBuilder;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _checkingExistingConfig = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _bootstrapIfAlreadyConfigured();
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _bootstrapIfAlreadyConfigured() async {
    try {
      final hasDevice = await widget.authRepository.hasDeviceRegistration();
      if (!mounted) return;
      if (hasDevice) {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: widget.statusPageBuilder),
        );
        return;
      }
    } finally {
      if (mounted) {
        setState(() => _checkingExistingConfig = false);
      }
    }
  }

  Future<void> _onLogin() async {
    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      await widget.authRepository.login(
        username: _usernameController.text.trim(),
        password: _passwordController.text,
      );

      if (!mounted) return;
      final hasDevice = await widget.authRepository.hasDeviceRegistration();
      if (!mounted) return;

      if (hasDevice) {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: widget.statusPageBuilder),
        );
      } else {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => DeviceRegistrationPage(
              authRepository: widget.authRepository,
              statusPageBuilder: widget.statusPageBuilder,
            ),
          ),
        );
      }
    } catch (error) {
      setState(() {
        _error = error.toString();
      });
    } finally {
      if (mounted) {
        setState(() {
          _submitting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_checkingExistingConfig) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator.adaptive()),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Photovault Login')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _usernameController,
              decoration: const InputDecoration(labelText: 'Username'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passwordController,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Password'),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _submitting ? null : _onLogin,
              child: _submitting
                  ? const CircularProgressIndicator.adaptive()
                  : const Text('Login'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: Colors.red)),
            ],
          ],
        ),
      ),
    );
  }
}
