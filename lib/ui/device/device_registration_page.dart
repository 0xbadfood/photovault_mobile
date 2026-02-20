import 'package:flutter/material.dart';

import '../../auth/auth_repository.dart';

class DeviceRegistrationPage extends StatefulWidget {
  const DeviceRegistrationPage({
    super.key,
    required this.authRepository,
    required this.statusPageBuilder,
  });

  final AuthRepository authRepository;
  final WidgetBuilder statusPageBuilder;

  @override
  State<DeviceRegistrationPage> createState() => _DeviceRegistrationPageState();
}

class _DeviceRegistrationPageState extends State<DeviceRegistrationPage> {
  bool _submitting = false;
  String? _error;

  Future<void> _register() async {
    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      await widget.authRepository.registerDevice();
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: widget.statusPageBuilder),
      );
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
    return Scaffold(
      appBar: AppBar(title: const Text('Register Device')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'This step links this phone to your Photovault account. '
              'Once successful, this screen will not appear again.',
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _submitting ? null : _register,
              child: _submitting
                  ? const CircularProgressIndicator.adaptive()
                  : const Text('Register Device'),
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
