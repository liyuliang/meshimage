import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'api_client.dart';

class OidcPkcePair {
  final String verifier;
  final String challenge;
  const OidcPkcePair({required this.verifier, required this.challenge});
}

class OidcService {
  static const String redirectUri = 'ltd.kutu.meshimage://callback';
  static const MethodChannel _channel = MethodChannel('meshimage/oidc');

  static String _base64UrlNoPad(List<int> bytes) {
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static OidcPkcePair generatePkcePair() {
    final rng = Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    final verifier = _base64UrlNoPad(bytes);
    final digest = sha256.convert(utf8.encode(verifier));
    final challenge = _base64UrlNoPad(digest.bytes);
    return OidcPkcePair(verifier: verifier, challenge: challenge);
  }

  static Uri buildAuthUrl({
    required String endpoint,
    required String appId,
    required String codeChallenge,
    String? resource,
  }) {
    final cleanEndpoint = endpoint.replaceAll(RegExp(r'/$'), '');
    final params = <String, String>{
      'client_id': appId,
      'redirect_uri': redirectUri,
      'response_type': 'code',
      'scope': 'openid profile email',
      'code_challenge': codeChallenge,
      'code_challenge_method': 'S256',
    };
    if (resource != null && resource.isNotEmpty) {
      params['resource'] = resource;
    }
    return Uri.parse('$cleanEndpoint/oidc/auth').replace(queryParameters: params);
  }

  static Future<({String token, int userId, String username})> authenticate(MeshImageApiClient api) async {
    final cfg = await api.getOIDCConfig();
    final enabled = cfg['enabled'] == true;
    final endpoint = (cfg['endpoint'] ?? '') as String;
    final appId = (cfg['app_id'] ?? '') as String;
    final resource = (cfg['resource'] ?? '') as String;
    if (!enabled || endpoint.isEmpty || appId.isEmpty) {
      throw Exception('服务端尚未配置 Logto OIDC');
    }

    final pkce = generatePkcePair();
    final authUrl = buildAuthUrl(
      endpoint: endpoint,
      appId: appId,
      codeChallenge: pkce.challenge,
      resource: resource,
    );

    String? callbackRaw;
    try {
      callbackRaw = await _channel.invokeMethod<String>('launchOidcAuth', {
        'url': authUrl.toString(),
        'redirectUri': redirectUri,
      });
    } on PlatformException catch (e) {
      if (e.code == 'CANCELLED') {
        throw Exception('已取消登录');
      }
      throw Exception(e.message ?? e.code);
    }
    if (callbackRaw == null || callbackRaw.isEmpty) {
      throw Exception('未收到 OIDC 回调');
    }
    final cbUri = Uri.parse(callbackRaw);
    final err = cbUri.queryParameters['error'];
    if (err != null && err.isNotEmpty) {
      throw Exception(cbUri.queryParameters['error_description'] ?? err);
    }
    final code = cbUri.queryParameters['code'] ?? '';
    if (code.isEmpty) {
      throw Exception('OIDC 回调缺少授权码 code');
    }

    final res = await api.loginWithOIDC(
      code: code,
      redirectUri: redirectUri,
      codeVerifier: pkce.verifier,
    );
    final user = (res['user'] as Map<String, dynamic>?) ?? {};
    final uid = (user['id'] ?? 1) as int;
    final uname = (user['username'] ?? 'oidc-user') as String;
    return (token: api.token, userId: uid, username: uname);
  }
}
