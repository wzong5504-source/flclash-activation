import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// 本版构建号：每次发布新版递增。服务器可设置最低允许构建号，
/// 低于最低值的旧版打开时会强制更新。
const int kAppBuild = 15;

/// 账号登录门（废除激活码）：登录网站账号，买过安装包的账号才能使用，
/// 一账号限一手机一电脑。启动、回到前台、运行中每 10 分钟向服务器复查，
/// 登录失效退回登录页；版本过旧时强制更新。网络不通时不拦截已登录用户。
/// 关键架构：child（Application）始终挂载渲染，未登录时登录页以 overlay
/// 盖在上面，绝不挡住 Application——旧激活门挡住 Application 导致
/// Windows 窗口 show() 永不执行、窗口不显示。
class ActivationGate extends StatefulWidget {
  const ActivationGate({super.key, required this.child});

  final Widget child;

  @override
  State<ActivationGate> createState() => _ActivationGateState();
}

class _ActivationGateState extends State<ActivationGate>
    with WidgetsBindingObserver {
  bool? _loggedIn;
  bool _busy = false;
  String? _error;
  String? _forceUpdateUrl;
  String? _forceUpdateMessage;
  DateTime? _lastCheck;
  Timer? _timer;
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  String get _platform => Platform.isWindows ? 'windows' : 'android';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(
      const Duration(minutes: 10),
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
    final token = prefs.getString('app_login_token') ?? '';
    setState(() {
      _loggedIn = token.isNotEmpty;
      _emailController.text = prefs.getString('app_login_email') ?? '';
    });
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

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> payload,
  ) async {
    final client = _client();
    try {
      final request = await client.postUrl(
        Uri.parse('https://flclash.520096.xyz$path'),
      );
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(payload));
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      return jsonDecode(body) as Map<String, dynamic>;
    } finally {
      client.close();
    }
  }

  void _applyForceUpdate(Map<String, dynamic> data) {
    if (data['force_update'] == true) {
      setState(() {
        _forceUpdateUrl = data['download_url'] as String?;
        _forceUpdateMessage =
            (data['message'] as String?) ?? '发现新版本，请更新后继续使用';
      });
    }
  }

  /// 向服务器复查登录状态与最低版本。网络失败时静默放行。
  Future<void> _checkServer({
    bool force = false,
    Duration? minInterval,
  }) async {
    final now = DateTime.now();
    final interval = minInterval ?? const Duration(minutes: 10);
    if (!force &&
        _lastCheck != null &&
        now.difference(_lastCheck!) < interval) {
      return;
    }
    _lastCheck = now;
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('app_login_token') ?? '';
      final device = await _deviceId(prefs);
      final data = await _post('/api/app-check-login', {
        'token': token,
        'device': device,
        'platform': _platform,
        'build': kAppBuild,
      });
      if (!mounted) return;
      _applyForceUpdate(data);
      if (_loggedIn == true && data['login'] == 'invalid') {
        await prefs.remove('app_login_token');
        if (!mounted) return;
        setState(() {
          _loggedIn = false;
          _error = '登录已失效，请重新登录';
        });
      }
    } catch (_) {
      // 网络不通不拦截，继续按本地状态使用。
    }
  }

  Future<void> _submit() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() => _error = '请输入邮箱和密码');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final device = await _deviceId(prefs);
      final data = await _post('/api/app-login', {
        'email': email,
        'password': password,
        'device': device,
        'platform': _platform,
        'build': kAppBuild,
      });
      if (data['ok'] == true) {
        await prefs.setString('app_login_token', data['token'] as String);
        await prefs.setString('app_login_email', email);
        if (!mounted) return;
        _applyForceUpdate(data);
        setState(() => _loggedIn = true);
      } else {
        if (!mounted) return;
        setState(() => _error = (data['error'] as String?) ?? '登录失败');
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
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Widget _overlayPage({required List<Widget> children}) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _forceUpdatePage() {
    return _overlayPage(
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
          '旧版本已停止使用，请下载新版覆盖安装，登录状态会保留。',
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
    );
  }

  Widget _loginPage() {
    return _overlayPage(
      children: [
        const Text(
          'FlClash',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 32, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        const Text(
          '请登录网站账号后使用',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 16, color: Colors.grey),
        ),
        const SizedBox(height: 32),
        TextField(
          controller: _emailController,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: '邮箱',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _passwordController,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: '密码',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (_) => _busy ? null : _submit(),
        ),
        if (_error != null) ...[
          const SizedBox(height: 16),
          Text(
            _error!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.red),
          ),
        ],
        const SizedBox(height: 24),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? '登录中…' : '登录'),
        ),
        const SizedBox(height: 16),
        TextButton(
          onPressed: () => launchUrl(
            Uri.parse('https://flclash.520096.xyz'),
            mode: LaunchMode.externalApplication,
          ),
          child: const Text('购买安装包'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // Application 始终挂载；未登录/强制更新时 overlay 盖住，绝不挡住它。
    Widget? overlay;
    if (_forceUpdateUrl != null || _forceUpdateMessage != null) {
      overlay = _forceUpdatePage();
    } else if (_loggedIn != true) {
      overlay = _loginPage();
    }
    return Stack(
      children: [
        widget.child,
        if (overlay != null) Positioned.fill(child: overlay),
      ],
    );
  }
}
