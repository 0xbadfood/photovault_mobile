// ignore_for_file: avoid_print

import 'dart:io';
import 'dart:typed_data';

import 'package:photovault_flutter_new/network/protocol_client.dart';

Future<void> main() async {
  final clientUuid = _env('PV_E2E_CLIENT_UUID');
  final deviceId = _env('PV_E2E_DEVICE_ID');
  final uniqueId = _env('PV_E2E_UNIQUE_ID');
  final clientPriv = await File(_env('PV_E2E_CLIENT_PRIV')).readAsString();
  final serverPub = await File(_env('PV_E2E_SERVER_PUB')).readAsString();
  final testFile = File(_env('PV_E2E_TEST_FILE'));

  const host = '127.0.0.1';
  const port = 7070;
  const chunkSize = 4 * 1024 * 1024;
  const breakAfterChunks = 7;

  final fileSize = await testFile.length();
  final totalChunks = (fileSize / chunkSize).ceil();

  print('E2E start: file=${testFile.path} size=$fileSize chunks=$totalChunks');

  final clientA = ProtocolClient(baseUrl: 'http://127.0.0.1:7070');
  await clientA.dataConnectionInit(
    clientUuid: clientUuid,
    uniqueId: uniqueId,
    deviceId: deviceId,
    inetHost: host,
    inetPort: port,
    serverPublicKeyPem: serverPub,
    clientPrivateKeyPem: clientPriv,
  );

  final rafA = await testFile.open(mode: FileMode.read);
  try {
    for (var seq = 1; seq <= breakAfterChunks; seq++) {
      final offset = (seq - 1) * chunkSize;
      await rafA.setPosition(offset);
      final remain = fileSize - offset;
      final toRead = remain > chunkSize ? chunkSize : remain;
      final buffer = Uint8List(toRead);
      final read = await rafA.readInto(buffer);
      if (read <= 0) break;
      final payload = Uint8List.sublistView(buffer, 0, read);

      final r = await clientA.sendChunk(
        deviceId: deviceId,
        uniqueId: uniqueId,
        filePath: testFile.path,
        offset: offset,
        chunk: payload,
        isLastChunk: false,
      );
      if (!r.accepted) {
        throw StateError('Phase-1 chunk $seq rejected');
      }
    }
  } finally {
    await rafA.close();
  }

  await clientA.closeAllTransfers();
  print('Phase-1 interrupted after $breakAfterChunks chunks');

  final clientB = ProtocolClient(baseUrl: 'http://127.0.0.1:7070');
  await clientB.dataConnectionInit(
    clientUuid: clientUuid,
    uniqueId: uniqueId,
    deviceId: deviceId,
    inetHost: host,
    inetPort: port,
    serverPublicKeyPem: serverPub,
    clientPrivateKeyPem: clientPriv,
  );

  var acceptedChunks = 0;
  final rafB = await testFile.open(mode: FileMode.read);
  try {
    for (var seq = 1; seq <= totalChunks; seq++) {
      final offset = (seq - 1) * chunkSize;
      await rafB.setPosition(offset);
      final remain = fileSize - offset;
      final toRead = remain > chunkSize ? chunkSize : remain;
      final buffer = Uint8List(toRead);
      final read = await rafB.readInto(buffer);
      if (read <= 0) break;
      final payload = Uint8List.sublistView(buffer, 0, read);

      final r = await clientB.sendChunk(
        deviceId: deviceId,
        uniqueId: uniqueId,
        filePath: testFile.path,
        offset: offset,
        chunk: payload,
        isLastChunk: seq == totalChunks,
      );
      if (!r.accepted) {
        throw StateError('Phase-2 chunk $seq rejected');
      }
      acceptedChunks += 1;
    }
  } finally {
    await rafB.close();
    await clientB.closeAllTransfers();
  }

  print('Phase-2 complete: processed $acceptedChunks chunk-steps');
  print('E2E done');
}

String _env(String key) {
  final value = Platform.environment[key];
  if (value == null || value.isEmpty) {
    throw StateError('Missing env var: $key');
  }
  return value;
}
