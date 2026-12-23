import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 首次打开的激活码验证页：验证通过后本地记住，之后直接进主界面。
/// 其余界面与功能保持原样。
class ActivationGate extends StatefulWidget {
  const ActivationGate({super.key, required this.child});

  final Widget child;

  @override
  State<ActivationGate> createState() => _ActivationGateState();
}

class _ActivationGateState extends State<ActivationGate> {
  bool? _activated;
  bool _busy = false;
  String? _error;
  final _controller = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _activated = prefs.getBool('activated') ?? false);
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
      final client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 15);
      client.findProxy = (_) => 'DIRECT';
      client.userAgent =
          'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';
      final request = await client.postUrl(
        Uri.parse('https://flclash.520096.xyz/api/activate'),
      );
      request.headers.contentType = ContentType.json;
      request.write(
        jsonEncode({
          'code': code,
          'device': device,
          'platform': Platform.isWindows ? 'windows' : 'android',
        }),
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
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_activated == null) {
      return const MaterialApp(
        home: Scaffold(body: Center(child: CircularProgressIndicator())),
      );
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
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
