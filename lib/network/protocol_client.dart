import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as c;
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart';
import '../logging/client_logger.dart';

class InitSyncResponse {
  const InitSyncResponse({
    required this.completedPaths,
    required this.partialOffsets,
  });

  final Set<String> completedPaths;
  final Map<String, int> partialOffsets;
}

class UploadChunkResult {
  const UploadChunkResult({
    required this.accepted,
    required this.nextOffset,
    this.isFileComplete = false,
  });

  final bool accepted;
  final int nextOffset;
  final bool isFileComplete;
}

class ProtocolClient {
  ProtocolClient({required String baseUrl}) : _baseUrl = baseUrl;

  final String _baseUrl;
  final c.AesGcm _aesGcm = c.AesGcm.with256bits();
  final Map<String, _TransferChannel> _activeTransfers = {};

  _ProtocolSession? _session;
  
  /// Returns true if currently using inet connection (expensive)
  bool get isUsingInet => _session?.source == 'inet';

  Future<void> closeAllTransfers() async {
    final keys = _activeTransfers.keys.toList(growable: false);
    for (final key in keys) {
      await _abortTransfer(key);
    }
  }

  Future<InitSyncResponse> dataConnectionInit({
    required String clientUuid,
    required String uniqueId,
    required String deviceId,
    required String lanHost,
    required int lanPort,
    required String inetHost,
    required int inetPort,
    required String serverPublicKeyPem,
    required String clientPrivateKeyPem,
  }) async {
    await _connectionInit(
      clientUuid: clientUuid,
      uniqueId: uniqueId,
      deviceId: deviceId,
      lanHost: lanHost,
      lanPort: lanPort,
      inetHost: inetHost,
      inetPort: inetPort,
      serverPublicKeyPem: serverPublicKeyPem,
      clientPrivateKeyPem: clientPrivateKeyPem,
    );

    final session = _session;
    if (session == null) {
      throw StateError('Session handshake failed.');
    }

    final channel = await _openChannel(host: session.host, port: session.port);
    try {
      await ClientLogger.instance.log(
        tag: 'PROTO',
        message:
            'DATA_CONNECTION_INIT start host=${session.host} port=${session.port} session=${session.sessionId}',
      );
      await _sendAesPayload(
        channel,
        session,
        const {'type': 'DATA_CONNECTION_INIT'},
      );
      final resp = await _recvAesPayload(channel, session);
      final transferStatus =
          (resp['transfer_status'] as Map<dynamic, dynamic>?) ?? const {};

      final completed = <String>{};
      final partial = <String, int>{};

      transferStatus.forEach((dynamic key, dynamic value) {
        final filename = key.toString();
        final item = value as Map<dynamic, dynamic>? ?? const {};
        final status = item['status']?.toString() ?? '';
        if (status == 'complete') {
          completed.add(filename);
        } else if (status == 'incomplete') {
          partial[filename] = 0;
        }
      });

      await ClientLogger.instance.log(
        tag: 'PROTO',
        message:
            'DATA_CONNECTION_INIT ok host=${session.host} port=${session.port} completed=${completed.length} partial=${partial.length}',
      );

      return InitSyncResponse(completedPaths: completed, partialOffsets: partial);
    } finally {
      await channel.close();
    }
  }

  Future<UploadChunkResult> sendChunk({
    required String deviceId,
    required String uniqueId,
    required String filePath,
    String? uploadNameHint,
    int? fileSizeHint,
    String? fileChecksumHint,
    required int offset,
    required Uint8List chunk,
    required bool isLastChunk,
  }) async {
    final session = _session;
    if (session == null) {
      throw StateError('Protocol session not initialized.');
    }

    final transfer = await _getOrCreateTransfer(
      filePath: filePath,
      deviceId: deviceId,
      uniqueId: uniqueId,
      preferredChunkSize: chunk.length,
      uploadNameHint: uploadNameHint,
      fileSizeHint: fileSizeHint,
      fileChecksumHint: fileChecksumHint,
    );

    if (transfer.alreadyPresent) {
      await _finalizeTransfer(filePath);
      return UploadChunkResult(
        accepted: true,
        nextOffset: transfer.fileSize,
        isFileComplete: true,
      );
    }

    try {
      final seq = (offset ~/ transfer.chunkSize) + 1;
      final nextOffset = offset + chunk.length;

      if (!transfer.shouldSendSeq(seq)) {
        if (isLastChunk) {
          final ok = await _finalizeRemoteTransfer(transfer, session);
          if (ok) {
            await _finalizeTransfer(filePath);
          } else {
            await _abortTransfer(filePath);
          }
          return UploadChunkResult(
            accepted: ok,
            nextOffset: ok ? nextOffset : offset,
            isFileComplete: ok,
          );
        }

        return UploadChunkResult(
          accepted: true,
          nextOffset: nextOffset,
          isFileComplete: false,
        );
      }

      final payload = {
        'type': 'SEND_CHUNK_FILE',
        'filename': transfer.filename,
        'chunk_seq': seq,
        'chunk_checksum': sha256.convert(chunk).toString(),
        'chunk_bytes': base64Encode(chunk),
      };

      await _sendAesPayload(transfer.channel, session, payload);
      final resp = await _recvAesPayload(transfer.channel, session);
      if (resp['type'] != 'CHUNK_OK') {
        await _abortTransfer(filePath);
        return UploadChunkResult(accepted: false, nextOffset: offset);
      }

      transfer.markSent(seq);
      if (!isLastChunk) {
        return UploadChunkResult(
          accepted: true,
          nextOffset: nextOffset,
          isFileComplete: false,
        );
      }

      final ok = await _finalizeRemoteTransfer(transfer, session);
      if (ok) {
        await _finalizeTransfer(filePath);
      } else {
        await _abortTransfer(filePath);
      }

      return UploadChunkResult(
        accepted: ok,
        nextOffset: ok ? nextOffset : offset,
        isFileComplete: ok,
      );
    } catch (_) {
      await _abortTransfer(filePath);
      rethrow;
    }
  }

  Future<void> _connectionInit({
    required String clientUuid,
    required String uniqueId,
    required String deviceId,
    required String lanHost,
    required int lanPort,
    required String inetHost,
    required int inetPort,
    required String serverPublicKeyPem,
    required String clientPrivateKeyPem,
  }) async {
    final rawPayload = utf8.encode(
      jsonEncode(
        {
          'client_uuid': clientUuid,
          'unique_id_string': uniqueId,
        },
      ),
    );

    final encrypted = _rsaEncrypt(
      pemPublicKey: serverPublicKeyPem,
      plain: Uint8List.fromList(rawPayload),
    );

    final candidates = <({String host, int port, String source})>[];
    
    // Try LAN first (Zeroconf IP on port 7070)
    if (lanHost.isNotEmpty) {
      candidates.add((
        host: lanHost,
        port: 7070,  // Data transfer always on 7070 for LAN
        source: 'lan'
      ));
    }
    
    // Try inet fallback (internet-accessible address)
    if (inetHost.isNotEmpty && inetPort > 0) {
      candidates.add((
        host: inetHost,
        port: inetPort,
        source: 'inet'
      ));
    }

    final seen = <String>{};
    Object? lastError;
    for (final candidate in candidates) {
      final key = '${candidate.host}:${candidate.port}';
      if (!seen.add(key)) continue;

      try {
        await ClientLogger.instance.log(
          tag: 'PROTO',
          message: 'CONNECTION_INIT try source=${candidate.source} host=${candidate.host} port=${candidate.port}',
        );
        final channel = await _openChannel(
          host: candidate.host,
          port: candidate.port,
        );
        try {
          await _sendFrame(channel, {'encrypted': base64Encode(encrypted)});
          final resp = await _recvFrame(channel);
          if ((resp['type'] as String?) != 'SESSION_KEY') {
            throw StateError('Expected SESSION_KEY, got ${resp['type']}');
          }

          final wrapped = base64Decode(resp['wrapped_key'] as String);
          final sessionKey = _rsaDecrypt(
            pemPrivateKey: clientPrivateKeyPem,
            cipher: wrapped,
          );

          _session = _ProtocolSession(
            host: candidate.host,
            port: candidate.port,
            sessionId: resp['session_id'] as String,
            sessionKey: sessionKey,
            source: candidate.source,
          );
          await ClientLogger.instance.log(
            tag: 'PROTO',
            message:
                'CONNECTION_INIT ok source=${candidate.source} host=${candidate.host} port=${candidate.port} session_id=${_session!.sessionId}',
          );
          return;
        } finally {
          await channel.close();
        }
      } catch (e) {
        lastError = e;
        await ClientLogger.instance.log(
          tag: 'PROTO',
          message:
              'CONNECTION_INIT fail source=${candidate.source} host=${candidate.host} port=${candidate.port} error=$e',
        );
      }
    }

    throw StateError(
      'Failed to establish backup protocol session. Last error: $lastError',
    );
  }

  Future<_TransferChannel> _getOrCreateTransfer({
    required String filePath,
    required String deviceId,
    required String uniqueId,
    required int preferredChunkSize,
    String? uploadNameHint,
    int? fileSizeHint,
    String? fileChecksumHint,
  }) async {
    final existing = _activeTransfers[filePath];
    if (existing != null) {
      return existing;
    }

    final session = _session;
    if (session == null) {
      throw StateError('Missing protocol session.');
    }

    final channel = await _openChannel(host: session.host, port: session.port);
    try {
      final bool isContentUri = filePath.startsWith('content://');
      final uploadName = _safeUploadName(uploadNameHint, filePath);
      final file = isContentUri ? null : File(filePath);
      final fileSize = isContentUri
          ? (fileSizeHint ?? 0)
          : await file!.length();
      final fileChecksum = isContentUri
          ? (fileChecksumHint ?? '')
          : await _sha256File(file!);
      if (fileSize <= 0 || fileChecksum.isEmpty) {
        throw StateError('Missing file metadata for $filePath');
      }
      final chunkSize = preferredChunkSize <= 0
          ? 4 * 1024 * 1024
          : preferredChunkSize;
      final numChunks = fileSize == 0 ? 1 : (fileSize / chunkSize).ceil();
      final lastChunkSize = fileSize == 0
          ? chunkSize
          : (fileSize % chunkSize == 0 ? chunkSize : fileSize % chunkSize);

      await _sendAesPayload(
        channel,
        session,
        {
          'type': 'DATA_FILE_RETRANSMIT',
          'filename': uploadName,
        },
      );
      final retransmitResp = await _recvAesPayload(channel, session);
      final retransmitType = retransmitResp['type'] as String?;
      if (retransmitType == 'FILE_ALREADY_OK') {
        final done = _TransferChannel(
          channel: channel,
          filename: uploadName,
          fileSize: fileSize,
          chunkSize: chunkSize,
          alreadyPresent: true,
        );
        _activeTransfers[filePath] = done;
        return done;
      }

      if (retransmitType == 'DATA_FILE_RETRANSMIT_ACCEPTED') {
        final missingRaw =
            (retransmitResp['missing_chunks'] as List<dynamic>? ?? const []);
        final missing = missingRaw
            .map((dynamic e) => (e as num).toInt())
            .toSet();
        final retransmit = _TransferChannel(
          channel: channel,
          filename: uploadName,
          fileSize: fileSize,
          chunkSize: chunkSize,
          missingSeqs: missing,
        );
        _activeTransfers[filePath] = retransmit;
        return retransmit;
      }

      await _sendAesPayload(
        channel,
        session,
        {
          'type': 'DATA_FILE_TRANSMIT',
          'filename': uploadName,
          'path_on_device': p.dirname(filePath),
          'filesize': fileSize,
          'checksum': fileChecksum,
          'num_chunks': numChunks,
          'chunk_size': chunkSize,
          'last_chunk_size': lastChunkSize,
          'device_id': deviceId,
          'unique_id': uniqueId,
        },
      );

      final resp = await _recvAesPayload(channel, session);
      final type = resp['type'] as String?;
      if (type == 'FILE_ALREADY_PRESENT') {
        final done = _TransferChannel(
          channel: channel,
          filename: uploadName,
          fileSize: fileSize,
          chunkSize: chunkSize,
          alreadyPresent: true,
        );
        _activeTransfers[filePath] = done;
        return done;
      }

      if (type != 'DATA_FILE_TRANSFER_REQ_ACCEPTED') {
        throw StateError('File transfer init rejected: ${resp['type']}');
      }

      final created = _TransferChannel(
        channel: channel,
        filename: uploadName,
        fileSize: fileSize,
        chunkSize: chunkSize,
      );
      _activeTransfers[filePath] = created;
      return created;
    } catch (_) {
      await channel.close();
      rethrow;
    }
  }

  Future<void> _finalizeTransfer(String filePath) async {
    final transfer = _activeTransfers.remove(filePath);
    if (transfer != null) {
      await transfer.channel.close();
    }
  }

  Future<void> _abortTransfer(String filePath) async {
    final transfer = _activeTransfers.remove(filePath);
    if (transfer != null) {
      await transfer.channel.close();
    }
  }

  Future<bool> _finalizeRemoteTransfer(
    _TransferChannel transfer,
    _ProtocolSession session,
  ) async {
    await _sendAesPayload(
      transfer.channel,
      session,
      {'type': 'T_OK', 'filename': transfer.filename},
    );
    final doneResp = await _recvAesPayload(transfer.channel, session);
    return doneResp['type'] == 'R_OK';
  }

  Future<void> _sendAesPayload(
    _SocketFrameChannel channel,
    _ProtocolSession session,
    Map<String, Object?> payload,
  ) async {
    final plain = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
    final nonce = _randomBytes(12);
    final secretBox = await _aesGcm.encrypt(
      plain,
      secretKey: c.SecretKey(session.sessionKey),
      nonce: nonce,
    );

    final cipherAndTag = Uint8List(
      secretBox.cipherText.length + secretBox.mac.bytes.length,
    )
      ..setRange(0, secretBox.cipherText.length, secretBox.cipherText)
      ..setRange(
        secretBox.cipherText.length,
        secretBox.cipherText.length + secretBox.mac.bytes.length,
        secretBox.mac.bytes,
      );

    await _sendFrame(channel, {
      'type': 'AES_MSG',
      'session_id': session.sessionId,
      'iv': base64Encode(nonce),
      'ciphertext': base64Encode(cipherAndTag),
    });
  }

  Future<Map<String, dynamic>> _recvAesPayload(
    _SocketFrameChannel channel,
    _ProtocolSession session,
  ) async {
    final frame = await _recvFrame(channel);
    if ((frame['type'] as String?) != 'AES_MSG') {
      throw StateError('Expected AES_MSG response, got ${frame['type']}');
    }

    final nonce = base64Decode(frame['iv'] as String);
    final rawCipher = base64Decode(frame['ciphertext'] as String);
    if (rawCipher.length < 16) {
      throw StateError('Invalid AES payload from server.');
    }

    final cipherText = rawCipher.sublist(0, rawCipher.length - 16);
    final tag = rawCipher.sublist(rawCipher.length - 16);
    final secretBox = c.SecretBox(
      cipherText,
      nonce: nonce,
      mac: c.Mac(tag),
    );
    final plain = await _aesGcm.decrypt(
      secretBox,
      secretKey: c.SecretKey(session.sessionKey),
    );

    return jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
  }

  Future<_SocketFrameChannel> _openChannel({
    required String host,
    required int port,
  }) async {
    final socket = await Socket.connect(host, port, timeout: const Duration(seconds: 10));
    return _SocketFrameChannel(socket);
  }

  Future<void> _sendFrame(_SocketFrameChannel channel, Map<String, Object?> frame) async {
    final payload = Uint8List.fromList(utf8.encode(jsonEncode(frame)));
    final header = ByteData(4)..setUint32(0, payload.length, Endian.big);
    channel.socket.add(header.buffer.asUint8List());
    channel.socket.add(payload);
    await channel.socket.flush();
  }

  Future<Map<String, dynamic>> _recvFrame(_SocketFrameChannel channel) async {
    final hdr = await channel.reader.readExact(4);
    final len = ByteData.sublistView(hdr).getUint32(0, Endian.big);
    final body = await channel.reader.readExact(len);
    return jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
  }

  Uint8List _rsaEncrypt({
    required String pemPublicKey,
    required Uint8List plain,
  }) {
    final publicKey = CryptoUtils.rsaPublicKeyFromPem(pemPublicKey);
    final cipher = OAEPEncoding.withSHA256(RSAEngine())
      ..init(true, PublicKeyParameter<RSAPublicKey>(publicKey));
    final maxInput = cipher.inputBlockSize;
    if (plain.length > maxInput) {
      throw StateError(
        'Connection init payload too large for single RSA block: '
        '${plain.length} bytes > $maxInput bytes',
      );
    }
    return cipher.process(plain);
  }

  Uint8List _rsaDecrypt({
    required String pemPrivateKey,
    required Uint8List cipher,
  }) {
    RSAPrivateKey privateKey;
    try {
      privateKey = CryptoUtils.rsaPrivateKeyFromPem(pemPrivateKey);
    } catch (_) {
      privateKey = CryptoUtils.rsaPrivateKeyFromPemPkcs1(pemPrivateKey);
    }
    final engine = OAEPEncoding.withSHA256(RSAEngine())
      ..init(false, PrivateKeyParameter<RSAPrivateKey>(privateKey));
    return _processRsaBlocks(engine, cipher);
  }

  Uint8List _processRsaBlocks(AsymmetricBlockCipher engine, Uint8List input) {
    final out = BytesBuilder(copy: false);
    final inputBlockSize = engine.inputBlockSize;
    var offset = 0;
    while (offset < input.length) {
      final chunkEnd = min(offset + inputBlockSize, input.length);
      final block = Uint8List.sublistView(input, offset, chunkEnd);
      out.add(engine.process(block));
      offset = chunkEnd;
    }
    return out.toBytes();
  }

  Future<String> _sha256File(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  Uint8List _randomBytes(int size) {
    final random = Random.secure();
    return Uint8List.fromList(List<int>.generate(size, (_) => random.nextInt(256)));
  }

  String _safeUploadName(String? hint, String filePath) {
    final raw =
        (hint == null || hint.trim().isEmpty) ? p.basename(filePath) : hint.trim();
    final base = p.basename(raw);
    final safe = base
        .replaceAll('\\', '_')
        .replaceAll('/', '_')
        .replaceAll('..', '_')
        .trim();
    if (safe.isEmpty) {
      return 'media';
    }
    return safe;
  }
}

class _ProtocolSession {
  const _ProtocolSession({
    required this.host,
    required this.port,
    required this.sessionId,
    required this.sessionKey,
    required this.source,
  });

  final String host;
  final int port;
  final String sessionId;
  final Uint8List sessionKey;
  final String source; // 'lan' or 'inet'
}

class _TransferChannel {
  const _TransferChannel({
    required this.channel,
    required this.filename,
    required this.fileSize,
    required this.chunkSize,
    this.missingSeqs,
    this.alreadyPresent = false,
  });

  final _SocketFrameChannel channel;
  final String filename;
  final int fileSize;
  final int chunkSize;
  final Set<int>? missingSeqs;
  final bool alreadyPresent;

  bool shouldSendSeq(int seq) {
    final missing = missingSeqs;
    if (missing == null) return true;
    return missing.contains(seq);
  }

  void markSent(int seq) {
    missingSeqs?.remove(seq);
  }
}

class _SocketFrameChannel {
  _SocketFrameChannel(this.socket) : reader = _SocketReader(socket);

  final Socket socket;
  final _SocketReader reader;

  Future<void> close() async {
    await reader.cancel();
    await socket.close();
  }
}

class _SocketReader {
  _SocketReader(Stream<Uint8List> stream) : _iterator = StreamIterator(stream);

  final StreamIterator<Uint8List> _iterator;
  Uint8List _buffer = Uint8List(0);
  int _cursor = 0;

  Future<Uint8List> readExact(int length) async {
    final output = Uint8List(length);
    var written = 0;

    while (written < length) {
      final available = _buffer.length - _cursor;
      if (available <= 0) {
        final moved = await _iterator.moveNext();
        if (!moved) {
          throw StateError('Socket closed while reading frame');
        }
        _buffer = _iterator.current;
        _cursor = 0;
        continue;
      }

      final remaining = length - written;
      final take = min(available, remaining);
      output.setRange(written, written + take, _buffer, _cursor);
      written += take;
      _cursor += take;
    }

    return output;
  }

  Future<void> cancel() async {
    await _iterator.cancel();
  }
}
