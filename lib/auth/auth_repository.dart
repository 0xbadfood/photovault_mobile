import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:pointycastle/key_generators/rsa_key_generator.dart';
import 'package:pointycastle/pointycastle.dart';
import 'package:pointycastle/random/fortuna_random.dart';

import '../device/device_identity_service.dart';
import '../logging/client_logger.dart';
import '../network/api_client.dart';
import 'session_manager.dart';

class AuthRepository {
  AuthRepository({
    required ApiClient apiClient,
    required SessionManager sessionManager,
    DeviceIdentityService? deviceIdentityService,
  })
      : _apiClient = apiClient,
        _sessionManager = sessionManager,
        _deviceIdentityService = deviceIdentityService ?? DeviceIdentityService();

  final ApiClient _apiClient;
  final SessionManager _sessionManager;
  final DeviceIdentityService _deviceIdentityService;

  Future<void> login({required String username, required String password}) async {
    await ClientLogger.instance.log(
      tag: 'CFG',
      message: 'Login request user=$username',
    );
    final token = await _apiClient.login(email: username, password: password);
    await _sessionManager.persistLogin(
      username: username,
      password: password,
      authToken: token,
    );
    await ClientLogger.instance.log(
      tag: 'CFG',
      message: 'Login success user=$username session_id=$token',
    );
  }

  Future<bool> hasDeviceRegistration() => _sessionManager.hasRegisteredDevice();

  Future<void> registerDevice() async {
    final credentials = await _sessionManager.getCredentials();
    if (credentials == null) {
      throw StateError('No cached credentials available.');
    }

    final deviceUuid = await _deviceIdentityService.getPersistentDeviceId();
    final clientUuid = deviceUuid;
    final keyPair = _buildClientPemPair();
    await ClientLogger.instance.log(
      tag: 'CFG',
      message: 'Register device start device_id=$deviceUuid client_id=$clientUuid',
    );

    final response = await _apiClient.registerDevice(
      email: credentials.$1,
      password: credentials.$2,
      clientPublicKeyPem: keyPair.$1,
      deviceUuid: deviceUuid,
      clientUuid: clientUuid,
    );

    await _sessionManager.persistDeviceRegistration(
      deviceId: response.deviceId,
      uniqueId: response.uniqueId,
      clientUuid: clientUuid,
      serverPublicKeyPem: response.serverPublicKeyPem,
      clientPrivateKeyPem: keyPair.$2,
      lanHost: response.lanHost,
      lanPort: response.lanPort,
      inetHost: response.inetHost,
      inetPort: response.inetPort,
      serverWebappUrl: response.serverWebappUrl,
    );
    await ClientLogger.instance.log(
      tag: 'CFG',
      message:
          'Register device success device_id=${response.deviceId} unique_id=${response.uniqueId} lan=${response.lanHost}:${response.lanPort} inet=${response.inetHost}:${response.inetPort}',
    );
  }

  (String, String) _buildClientPemPair() {
    final keyPair = _generateRsaKeyPair();
    final publicKey = keyPair.publicKey as RSAPublicKey;
    final privateKey = keyPair.privateKey as RSAPrivateKey;
    final publicPem = CryptoUtils.encodeRSAPublicKeyToPemPkcs1(publicKey);
    final privatePem = CryptoUtils.encodeRSAPrivateKeyToPemPkcs1(privateKey);
    return (publicPem, privatePem);
  }

  AsymmetricKeyPair<PublicKey, PrivateKey> _generateRsaKeyPair() {
    final secureRandom = FortunaRandom();
    final seed = Uint8List(32);
    final random = Random.secure();
    for (var i = 0; i < seed.length; i++) {
      seed[i] = random.nextInt(256);
    }
    secureRandom.seed(KeyParameter(seed));

    final generator = RSAKeyGenerator()
      ..init(
        ParametersWithRandom(
          RSAKeyGeneratorParameters(BigInt.parse('65537'), 2048, 64),
          secureRandom,
        ),
      );
    return generator.generateKeyPair();
  }

}
