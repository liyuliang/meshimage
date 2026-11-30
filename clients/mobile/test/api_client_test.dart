import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meshimage_mobile/screens/server_setup_screen.dart';
import 'package:meshimage_mobile/services/api_client.dart';

void main() {
  test('normalizeServerUrl adds http scheme and :8080 when omitted', () {
    expect(normalizeServerUrl('192.168.1.100'), 'http://192.168.1.100:8080');
    expect(normalizeServerUrl('http://10.0.0.2:9000/'), 'http://10.0.0.2:9000');
    expect(normalizeServerUrl('https://img.example.com/'), 'https://img.example.com');
  });
  test('MeshImageApiClient login, syncAlbums, and uploadBytesAndCommit with dedup', () async {
    final mock = MockClient((req) async {
      if (req.url.path == '/app/v1/auth/login') {
        return http.Response(jsonEncode({'token': 'jwt-123'}), 200);
      }
      if (req.url.path == '/app/v1/albums/sync') {
        return http.Response(
          jsonEncode({
            'assets': [
              {'id': 7, 'original_filename': 'ios.heic', 'storage_tier': 'ARCHIVE', 'restore_status': 'NONE'}
            ]
          }),
          200,
        );
      }
      if (req.url.path == '/app/v1/backup/batch-check') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode({'existing': body['hashes']}), 200);
      }
      if (req.url.path == '/app/v1/backup/commit') {
        return http.Response(jsonEncode({'id': 8}), 201);
      }
      return http.Response('not found', 404);
    });

    final api = MeshImageApiClient(baseUrl: 'http://127.0.0.1:8080', client: mock);
    final tok = await api.login(userId: 1, username: 'ios-user');
    expect(tok, 'jwt-123');

    final assets = await api.syncAlbums(userId: 1);
    expect(assets.length, 1);
    expect(assets.first.isArchivePendingRestore, true);

    await api.uploadBytesAndCommit(
      userId: 1,
      filename: 'test.jpg',
      bytes: Uint8List.fromList([1, 2, 3]),
    );
  });
}
