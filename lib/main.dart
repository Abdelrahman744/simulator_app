// lib/main.dart — Resilient App Lab (simplified)
//
// What this app teaches:
//   1. Check connectivity before calling the server
//   2. Use a timeout so we never wait forever
//   3. Retry with backoff (wait 1s, then 2s) only when retrying makes sense
//   4. Show friendly messages instead of raw errors

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

// Emulator reaches your PC at 10.0.2.2. For a real phone run:
//   flutter run --dart-define=SERVER_URL=http://<PC-LAN-IP>:8080
const serverUrl = String.fromEnvironment(
  'SERVER_URL',
  defaultValue: 'http://10.0.2.2:8080',
);

const requestTimeout = Duration(seconds: 5);
const maxAttempts = 3;
const modes = ['normal', 'slow', 'flaky', 'hangs'];

// A failed request: a friendly message + whether trying again could help.
class LoadError implements Exception {
  final String message;
  final bool canRetry;
  LoadError(this.message, {required this.canRetry});
}

void main() => runApp(
  MaterialApp(
    title: 'Resilient App Lab',
    theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
    home: const HomePage(),
  ),
);

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String _mode = 'normal';
  bool _loading = false;
  String _status = ''; // "Loading...", "Retrying in 2s...", "Cancelled."
  String? _error; // friendly error message, null = no error
  Map<String, dynamic>? _data; // last successful result

  // Each Load tap gets a number. Cancel (or leaving the screen) bumps the
  // counter, so an old load can tell "I was cancelled" and stop quietly.
  int _runId = 0;
  http.Client? _client;
  Timer? _slowTimer;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  @override
  void initState() {
    super.initState();
    _syncModeFromServer();
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      final online = results.any((r) => r != ConnectivityResult.none);
      if (online && _error != null && !_loading) {
        _load(); // auto-retry when network returns!
      }
    });
  }

  @override
  void dispose() {
    _runId++; // stops any load still running
    _client?.close();
    _slowTimer?.cancel();
    _connectivitySub?.cancel();
    super.dispose();
  }

  // ── Talking to the server ───────────────────────────────────────────────

  // Ask the server which mode it is in, so the dropdown matches (optional).
  Future<void> _syncModeFromServer() async {
    try {
      final res = await http
          .get(Uri.parse('$serverUrl/mode'))
          .timeout(const Duration(seconds: 3));
      final mode = jsonDecode(res.body)['mode'];
      if (modes.contains(mode) && mounted) setState(() => _mode = mode);
    } catch (_) {
      // Not important, ignore.
    }
  }

  // Tell the server to switch mode. No retry: one try is enough.
  Future<void> _changeMode(String mode) async {
    setState(() => _mode = mode);
    try {
      await http
          .post(Uri.parse('$serverUrl/mode?set=$mode'))
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't reach the server.")),
      );
    }
  }

  // One request. Returns the data, or throws a LoadError with a friendly message.
  Future<Map<String, dynamic>> _fetchOnce() async {
    final client = http.Client();
    _client = client; // saved so Cancel can close it
    try {
      final response = await client
          .get(Uri.parse('$serverUrl/data'))
          .timeout(requestTimeout);
      final code = response.statusCode;

      if (code == 200) return jsonDecode(response.body);
      if (code == 401) {
        throw LoadError('Please log in again.', canRetry: false);
      }
      if (code == 429 || code >= 500) {
        // Server-side trouble: it may work if we try again.
        throw LoadError('The server had a problem.', canRetry: true);
      }
      // Other 4xx: our request is wrong, retrying won't fix it.
      throw LoadError('The request was rejected.', canRetry: false);
    } on TimeoutException {
      throw LoadError('The server is taking too long.', canRetry: true);
    } on SocketException {
      throw LoadError("Can't reach the server.", canRetry: true);
    } on http.ClientException {
      throw LoadError("Can't reach the server.", canRetry: true);
    } finally {
      client.close();
    }
  }

  Future<bool> _isOffline() async {
    final results = await Connectivity().checkConnectivity();
    return results.every((r) => r == ConnectivityResult.none);
  }

  // ── The main flow: check network → request → retry if allowed ───────────
  Future<void> _load() async {
    final myRun = ++_runId;
    setState(() {
      _loading = true;
      _error = null;
      _status = 'Loading...';
    });

    _slowTimer?.cancel();
    _slowTimer = Timer(const Duration(seconds: 3), () {
      if (_loading && myRun == _runId && mounted) {
        setState(() => _status = 'Still working...');
      }
    });

    String? error;

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      // 1. Are we offline? Then don't even try.
      final offline = await _isOffline();
      if (myRun != _runId) return; // cancelled
      if (offline) {
        error = "You're offline. Turn off airplane mode and try again.";
        break;
      }

      // 2. Make the request.
      try {
        final data = await _fetchOnce();
        if (myRun != _runId) return; // cancelled
        _slowTimer?.cancel();
        setState(() {
          _data = data;
          _loading = false;
          _status = '';
        });
        return; // success, we're done
      } on LoadError catch (e) {
        if (myRun != _runId) return; // cancelled
        error = e.message;
        if (!e.canRetry) break; // retrying is pointless
      } catch (_) {
        if (myRun != _runId) return;
        error = 'Something went wrong.';
        break;
      }

      // 3. Failed but retryable: wait 1s, then 2s, then try again.
      if (attempt < maxAttempts) {
        final seconds = 1 << (attempt - 1); // 1, 2, 4...
        for (var t = seconds; t > 0; t--) {
          if (myRun != _runId) return;
          setState(() {
            _status = 'Retrying in ${t}s '
                '(attempt ${attempt + 1} of $maxAttempts)...';
          });
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        if (myRun != _runId) return; // cancelled
      }
    }

    // All attempts failed (or we stopped early).
    _slowTimer?.cancel();
    setState(() {
      _loading = false;
      _status = '';
      _error = error;
    });
  }

  void _cancel() {
    _runId++; // makes the running load stop
    _client?.close(); // aborts the request in flight
    _slowTimer?.cancel();
    setState(() {
      _loading = false;
      _status = 'Cancelled.';
    });
  }

  // ── The screen ──────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final data = _data;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Resilient App Lab'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Server mode dropdown (locked while loading)
          Row(
            children: [
              const Text(
                'Server mode:',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(width: 12),
              DropdownButton<String>(
                value: _mode,
                onChanged: _loading ? null : (m) => _changeMode(m!),
                items: [
                  for (final m in modes)
                    DropdownMenuItem(value: m, child: Text(m)),
                ],
              ),
            ],
          ),

          // Load / Cancel buttons
          Row(
            children: [
              ElevatedButton(
                onPressed: _loading ? null : _load,
                child: const Text('Load'),
              ),
              if (_loading) ...[
                const SizedBox(width: 12),
                OutlinedButton(onPressed: _cancel, child: const Text('Cancel')),
              ],
            ],
          ),

          // Status line with spinner
          if (_status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  if (_loading) ...[
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(child: Text(_status)),
                ],
              ),
            ),

          const SizedBox(height: 16),

          // Error message + Try again
          if (_error != null) ...[
            Row(
              children: [
                const Icon(Icons.error_outline, color: Colors.red),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(_error!, style: const TextStyle(color: Colors.red)),
                ),
              ],
            ),
            OutlinedButton.icon(
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh),
              label: const Text('Try again'),
            ),
            // We failed, but still have old data to show
            if (data != null)
              Container(
                padding: const EdgeInsets.all(8),
                margin: const EdgeInsets.only(top: 8),
                color: Colors.amber.shade100,
                child: const Text("Showing earlier data (couldn't refresh)"),
              ),
          ],

          // The data
          if (data != null) ...[
            const SizedBox(height: 8),
            Text(
              'Served at: ${data['servedAt']}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            for (final item in data['items'])
              ListTile(
                leading: const Icon(Icons.check_circle_outline),
                title: Text('$item'),
                dense: true,
              ),
          ],
        ],
      ),
    );
  }
}
