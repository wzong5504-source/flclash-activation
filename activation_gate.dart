import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

/// 本版构建号：每次发布新版递增。服务器可设置最低允许构建号，
/// 低于最低值的旧版打开时会强制更新。
const int kAppBuild = 14;

/// 激活门：首次打开输入激活码，成功后本地记住。停用后重新启用可自动恢复。
/// 每次启动（及回到前台、运行中每 10 分钟）向服务器复查：
/// 激活码被停用/删除后退回激活页；版本过旧时强制更新。
/// 网络不通时不拦截，避免直连被掐时误伤已激活用户。
class ActivationGate extends StatefulWidget {
  const ActivationGate({super.key, required this.child});

  final Widget child;

  @override
  State<ActivationGate> createState() => _ActivationGateState();
}

class _ActivationGateState extends State<ActivationGate>
    with WidgetsBindingObserver {
  bool? _activated;
  bool _busy = false;
  String? _error;
  String? _forceUpdateUrl;
  String? _forceUpdateMessage;
  DateTime? _lastCheck;
  Timer? _timer;
  final _controller = TextEditingController();

  String get _platform => Platform.isWindows ? 'windows' : 'android';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isWindows) {
      var tries = 0;
      Timer.periodic(const Duration(seconds: 1), (t) async {
        tries++;
        try {
          await windowManager.restore();
          await windowManager.setSize(const Size(900, 650));
          await windowManager.center();
          await windowManager.show();
          await windowManager.focus();
          await windowManager.setSkipTaskbar(false);
          final visible = await windowManager.isVisible();
          final bounds = await windowManager.getBounds();
          await File('${Directory.systemTemp.path}\\flclash-gate.log')
              .writeAsString('try $tries visible=$visible bounds=$bounds\n',
                  mode: FileMode.append);
        } catch (e) {
          await File('${Directory.systemTemp.path}\\flclash-gate.log')
              .writeAsString('try $tries error=$e\n', mode: FileMode.append);
        }
        if (tries >= 5) t.cancel();
      });
    }
    _timer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _checkServer(),
    );
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkServer(minInterval: const Duration(seconds: 60));
    }
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _activated = prefs.getBool('activated') ?? false);
    await _checkServer(force: true);
  }

  Future<String> _deviceId(SharedPreferences prefs) async {
    var id = prefs.getString('activation_device_id');
    if (id == null || id.isEmpty) {
      final rand = Random.secure();
      id = List.generate(
        32,
        (_) => rand.nextInt(16).toRadixString(16),
      ).join();
      await prefs.setString('activation_device_id', id);
    }
    return id;
  }

  HttpClient _client() {
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 8);
    client.findProxy = (_) => 'DIRECT';
    client.userAgent =
        'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';
    return client;
  }

  /// 向服务器复查激活状态与最低版本。网络失败时静默放行。
  Future<void> _checkServer({
    bool force = false,
    Duration? minInterval,
  }) async {
    final now = DateTime.now();
    final interval =
        minInterval ??
        (_activated == true
            ? const Duration(minutes: 10)
            : const Duration(seconds: 25));
    if (!force &&
        _lastCheck != null &&
        now.difference(_lastCheck!) < interval) {
      return;
    }
    _lastCheck = now;
    try {
      final prefs = await SharedPreferences.getInstance();
      final device = prefs.getString('activation_device_id') ?? '';
      final client = _client();
      final request = await client.postUrl(
        Uri.parse('https://flclash.520096.xyz/api/app-check'),
      );
      request.headers.contentType = ContentType.json;
      request.write(
        jsonEncode({
          'device': device,
          'platform': _platform,
          'build': kAppBuild,
        }),
      );
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      client.close();
      final data = jsonDecode(body) as Map<String, dynamic>;
      if (!mounted) return;
      if (data['force_update'] == true) {
        setState(() {
          _forceUpdateUrl = data['download_url'] as String?;
          _forceUpdateMessage =
              (data['message'] as String?) ?? '发现新版本，请更新后继续使用';
        });
        return;
      }
      if (_activated == false && data['activation'] == 'valid') {
        // 激活码在后台被重新启用：本机绑定仍在，自动恢复使用，无需重输激活码。
        await prefs.setBool('activated', true);
        if (!mounted) return;
        setState(() {
          _activated = true;
          _error = null;
        });
        return;
      }
      if (_activated == true && data['activation'] == 'invalid') {
        await prefs.setBool('activated', false);
        if (!mounted) return;
        setState(() {
          _activated = false;
          _error = '激活码已失效，请重新激活';
        });
      }
    } catch (_) {
      // 网络不通不拦截，继续按本地状态使用。
    }
  }

  Future<void> _submit() async {
    final code = _controller.text.trim();
    if (code.isEmpty) {
      setState(() => _error = '请输入激活码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final device = await _deviceId(prefs);
      final client = _client();
      client.connectionTimeout = const Duration(seconds: 15);
      final request = await client.postUrl(
        Uri.parse('https://flclash.520096.xyz/api/activate'),
      );
      request.headers.contentType = ContentType.json;
      request.write(
        jsonEncode({'code': code, 'device': device, 'platform': _platform}),
      );
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      client.close();
      final data = jsonDecode(body) as Map<String, dynamic>;
      if (data['ok'] == true) {
        await prefs.setBool('activated', true);
        if (!mounted) return;
        setState(() => _activated = true);
      } else {
        if (!mounted) return;
        setState(() => _error = (data['error'] as String?) ?? '激活失败');
      }
    } catch (e) {
      if (!mounted) return;
      final detail = e.toString();
      setState(
        () => _error =
            '网络连接失败，请检查网络后重试\n'
            '(${detail.length > 160 ? detail.substring(0, 160) : detail})',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  Widget _forceUpdatePage() {
    return MaterialApp(
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'FlClash',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 32, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _forceUpdateMessage ?? '发现新版本，请更新后继续使用',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 16),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    '旧版本已停止使用，请下载新版覆盖安装，激活状态会保留。',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, color: Colors.grey),
                  ),
                  if (_forceUpdateUrl != null) ...[
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: () => launchUrl(
                        Uri.parse(_forceUpdateUrl!),
                        mode: LaunchMode.externalApplication,
                      ),
                      child: const Text('下载新版'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_activated == null) {
      return const MaterialApp(
        home: Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }
    if (_forceUpdateUrl != null || _forceUpdateMessage != null) {
      return _forceUpdatePage();
    }
    if (_activated!) return widget.child;
    return MaterialApp(
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'FlClash',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 32, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    '请输入激活码后使用',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 16, color: Colors.grey),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '激活码请从订单页查看',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, color: Colors.grey),
                  ),
                  const SizedBox(height: 32),
                  TextField(
                    controller: _controller,
                    textAlign: TextAlign.center,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      hintText: 'XXXX-XXXX-XXXX-XXXX',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _busy ? null : _submit(),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.red),
                    ),
                  ],
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: Text(_busy ? '验证中…' : '激活'),
                  ),
                  const SizedBox(height: 16),
                  TextButton(
                    onPressed: () => launchUrl(
                      Uri.parse('https://flclash.520096.xyz'),
                      mode: LaunchMode.externalApplication,
                    ),
                    child: const Text('购买激活码'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
