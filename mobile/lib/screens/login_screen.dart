import 'package:flutter/material.dart';

import '../config.dart';
import '../services/api_client.dart';
import '../state/app_scope.dart';

class LoginScreen extends StatefulWidget {
  /// reauth = inloggningen har gått ut och samma person loggar in igen
  /// (köade tömningar ligger kvar och skickas efteråt).
  const LoginScreen({super.key, this.reauth = false});

  final bool reauth;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _server = TextEditingController();
  bool _busy = false;
  bool _showPassword = false;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final s = AppScope.read(context);
    if (_server.text.isEmpty) _server.text = s.api.baseUrl;
    if (widget.reauth && _user.text.isEmpty) _user.text = s.staff?.username ?? '';
  }

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    _server.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_user.text.trim().isEmpty || _pass.text.isEmpty) {
      setState(() => _error = 'Fyll i användarnamn och lösenord');
      return;
    }
    final urlError = ApiClient.validateUrl(_server.text);
    if (urlError != null) {
      setState(() => _error = urlError);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final s = AppScope.read(context);
    final nav = Navigator.of(context);
    try {
      await s.login(_server.text, _user.text, _pass.text);
      if (widget.reauth && mounted) nav.pop();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = 'Kunde inte logga in: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: widget.reauth ? AppBar(title: const Text('Logga in igen')) : null,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.all(24),
              shrinkWrap: true,
              children: [
                if (!widget.reauth) ...[
                  Center(
                    child: Image.asset('assets/logo.png', width: 112, height: 112, semanticLabel: 'Korgrundans logo'),
                  ),
                  const SizedBox(height: 12),
                  Text('Korgrundan',
                      textAlign: TextAlign.center, style: t.headlineLarge?.copyWith(fontWeight: FontWeight.w900)),
                  const SizedBox(height: 28),
                ],
                TextField(
                  controller: _user,
                  enabled: !widget.reauth,
                  autocorrect: false,
                  textInputAction: TextInputAction.next,
                  style: const TextStyle(fontSize: 22),
                  decoration: const InputDecoration(labelText: 'Användarnamn'),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _pass,
                  obscureText: !_showPassword,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                  style: const TextStyle(fontSize: 22),
                  decoration: InputDecoration(
                    labelText: 'Lösenord',
                    // Stor knapp för att visa lösenordet – lätt att skriva fel med handskar.
                    suffixIcon: IconButton(
                      tooltip: _showPassword ? 'Dölj lösenord' : 'Visa lösenord',
                      icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility, size: 30),
                      onPressed: () => setState(() => _showPassword = !_showPassword),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                SizedBox(
                  height: 72,
                  child: FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 3))
                        : const Text('LOGGA IN'),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  // liveRegion: skärmläsare läser upp felet direkt
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _error!,
                      style: TextStyle(
                          fontSize: 18, color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                if (AppConfig.allowServerChange)
                  ExpansionTile(
                    title: const Text('Serverinställning', style: TextStyle(fontSize: 18)),
                    tilePadding: EdgeInsets.zero,
                    children: [
                      TextField(
                        controller: _server,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        decoration: const InputDecoration(
                          labelText: 'Serveradress',
                          hintText: 'https://korgrundan.example.se',
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                  ),
                // Versionen behövs när någon ringer och frågar varför appen inte fungerar.
                if (!widget.reauth)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text('Version ${AppConfig.appVersion}',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 16, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
