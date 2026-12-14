// lib/main.dart — Performance & Energy Lab (Week 12)
//
// One screen, two modes. Switch between them and compare the server counters.
//
//   Technique      NAIVE                        OPTIMIZED
//   ------------   --------------------------   ----------------------------
//   Fields         everything                   only id, title, category
//   Compression    none                         gzip
//   List loading   all 60 items at once         10 per page, as you scroll
//   Images         400 x 400                    64 x 64 thumbnails
//   Likes          one request per tap          batches of 5, or every 5 s
//
// Only one package is needed:  flutter pub add http

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

// Emulator reaches your PC at 10.0.2.2. For a real phone run:
//   flutter run --dart-define=SERVER_URL=http://<PC-LAN-IP>:8080
const serverUrl = String.fromEnvironment(
  'SERVER_URL',
  defaultValue: 'http://10.0.2.2:8080',
);

// ── Settings you can play with ──────────────────────────────────────────────
const pageSize = 10; // optimized: items per page
const batchSize = 5; // optimized: send likes when this many are waiting...
const batchInterval = Duration(seconds: 5); // ...or when this much time passes
const requestTimeout = Duration(seconds: 15);

class Item {
  final int id;
  final String title;
  final String category;
  final String? description; // null in optimized mode (we did not ask for it)

  Item.fromJson(Map<String, dynamic> json)
    : id = json['id'] as int,
      title = json['title'] as String,
      category = json['category'] as String,
      description = json['description'] as String?;
}

void main() => runApp(
  MaterialApp(
    title: 'Performance Lab',
    theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
    home: const HomePage(),
  ),
);

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  bool _optimized = false; // false = Naive, true = Optimized

  // list state
  final List<Item> _items = [];
  bool _loading = false;
  bool _hasMore = true; // optimized: are there more pages?
  final ScrollController _scroll = ScrollController();

  // likes state
  final Set<int> _liked = {}; // ids the user tapped
  final List<int> _pendingLikes = []; // optimized: waiting to be sent
  Timer? _flushTimer;

  // server counters (null until "Refresh stats" is tapped)
  Map<String, dynamic>? _stats;

  // ── start / stop ─────────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this); // to notice "app went to background"
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  // Flush rule 3: when the app goes to the background, send what is waiting.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _flushLikes();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  // ── Loading the list ─────────────────────────────────────────────────────

  // The "Load items" button: start again from the top.
  void _startLoad() {
    setState(() {
      _items.clear();
      _hasMore = true;
    });
    _loadItems();
  }

  // Optimized only: when the user scrolls near the end, load the next page.
  void _onScroll() {
    if (!_optimized || _loading || !_hasMore || !_scroll.hasClients) return;
    if (_scroll.position.extentAfter < 300) _loadItems();
  }

  Future<void> _loadItems() async {
    if (_loading) return;
    setState(() => _loading = true);

    // Build the request. THIS is where the two modes differ.
    final Uri uri;
    final Map<String, String> headers;
    if (_optimized) {
      uri = Uri.parse('$serverUrl/items').replace(
        queryParameters: {
          'fields': 'id,title,category', // only what the list needs
          'offset': '${_items.length}', // which page
          'limit': '$pageSize',
        },
      );
      headers = {'Accept-Encoding': 'gzip'}; // "I can read compressed data"
    } else {
      uri = Uri.parse('$serverUrl/items'); // everything, all 60
      headers = {'Accept-Encoding': 'identity'}; // "do not compress"
    }

    try {
      final response = await http
          .get(uri, headers: headers)
          .timeout(requestTimeout);
      if (response.statusCode != 200) throw Exception('status ${response.statusCode}');

      final body = jsonDecode(response.body) as Map<String, dynamic>;
      final newItems = (body['items'] as List)
          .map((json) => Item.fromJson(json as Map<String, dynamic>))
          .toList();

      if (!mounted) return;
      setState(() {
        _items.addAll(newItems);
        _hasMore = _optimized && _items.length < (body['total'] as int);
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
      _toast("Couldn't load items. Is the server running?");
    }
  }

  // ── Likes ────────────────────────────────────────────────────────────────

  void _like(int id) {
    if (_liked.contains(id)) return; // one like per item
    setState(() => _liked.add(id));

    if (!_optimized) {
      // NAIVE: one request for every tap.
      unawaited(_sendLikes([id]));
      return;
    }

    // OPTIMIZED: put it in a waiting list and send in a batch.
    setState(() => _pendingLikes.add(id));
    if (_pendingLikes.length >= batchSize) {
      _flushLikes(); // flush rule 1: the batch is full
    } else {
      // flush rule 2: a timer, started by the first like in the batch
      _flushTimer ??= Timer(batchInterval, _flushLikes);
    }
  }

  // Send everything that is waiting, in ONE request.
  void _flushLikes() {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_pendingLikes.isEmpty) return;

    final ids = List<int>.from(_pendingLikes);
    if (mounted) setState(() => _pendingLikes.clear());
    unawaited(_sendLikes(ids));
  }

  Future<void> _sendLikes(List<int> ids) async {
    try {
      await http
          .post(
            Uri.parse('$serverUrl/like'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'ids': ids}),
          )
          .timeout(requestTimeout);
    } catch (_) {
      _toast("Couldn't send likes.");
    }
  }

  // ── Stats / reset / mode ─────────────────────────────────────────────────

  Future<void> _refreshStats() async {
    try {
      final response = await http
          .get(Uri.parse('$serverUrl/stats'))
          .timeout(requestTimeout);
      final stats = jsonDecode(response.body) as Map<String, dynamic>;
      if (mounted) setState(() => _stats = stats);
    } catch (_) {
      _toast("Couldn't read stats.");
    }
  }

  Future<void> _reset() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    try {
      await http.post(Uri.parse('$serverUrl/reset')).timeout(requestTimeout);
    } catch (_) {
      _toast("Couldn't reach the server.");
      return;
    }
    if (!mounted) return;
    setState(() {
      _items.clear();
      _liked.clear();
      _pendingLikes.clear();
      _hasMore = true;
    });
    _refreshStats();
  }

  void _setMode(bool optimized) {
    _flushLikes(); // do not lose likes that are waiting
    setState(() {
      _optimized = optimized;
      _items.clear();
      _liked.clear();
      _hasMore = true;
    });
  }

  // ── Screen ───────────────────────────────────────────────────────────────

  String _kb(Object? bytes) => (((bytes ?? 0) as num) / 1024).toStringAsFixed(1);
  int _count(String key) => (_stats?[key] ?? 0) as int;

  Widget _statsCard() {
    final s = _stats;
    final total = _count('totalBytes');
    final imagePercent = total == 0 ? 0 : _count('imageBytes') * 100 / total;
    final style = Theme.of(context).textTheme.bodyMedium;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: s == null
            ? Text('Tap "Refresh stats" to read the server counters.', style: style)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Requests: ${_count('requests')}   '
                    '(items ${_count('itemRequests')}, '
                    'images ${_count('imageRequests')}, '
                    'likes ${_count('likeRequests')})',
                    style: style,
                  ),
                  Text(
                    'Data sent: ${_kb(s['totalBytes'])} KB   '
                    '(images ${_kb(s['imageBytes'])} KB = ${imagePercent.toStringAsFixed(0)}%)',
                    style: style,
                  ),
                  Text(
                    'Item lists: ${_kb(s['jsonBytes'])} KB   '
                    'Likes received: ${_count('likesReceived')}   '
                    'Waiting to send: ${_pendingLikes.length}',
                    style: style,
                  ),
                ],
              ),
      ),
    );
  }

  Widget _itemTile(Item item) {
    final liked = _liked.contains(item.id);
    // Make the transfer-size difference visible in the UI too.
    final imageSize = _optimized ? 64 : 400;
    final displaySize = _optimized ? 64.0 : 400.0;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Image.network(
                '$serverUrl/image/${item.id}?size=$imageSize',
                width: displaySize,
                height: displaySize,
                fit: BoxFit.cover,
                cacheWidth: _optimized ? 64 : null,
                loadingBuilder: (context, child, progress) => progress == null
                    ? child
                    : SizedBox(
                        width: displaySize,
                        height: displaySize,
                        child: const Center(
                          child: CircularProgressIndicator(strokeWidth: 3),
                        ),
                      ),
                errorBuilder: (context, error, stack) => SizedBox(
                  width: displaySize,
                  height: displaySize,
                  child: const Icon(Icons.broken_image, size: 40),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _optimized ? 'Thumbnail · 64 × 64' : 'Full image · 400 × 400',
              style: Theme.of(context).textTheme.labelMedium,
            ),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.title, style: Theme.of(context).textTheme.titleMedium),
                      Text(
                        item.description == null
                            ? item.category
                            : '${item.category}\n${item.description}',
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(
                    liked ? Icons.favorite : Icons.favorite_border,
                    color: liked ? Colors.red : null,
                  ),
                  onPressed: () => _like(item.id),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // optimized: one extra row at the bottom shows a spinner while more pages exist
    final extraRow = _optimized && _hasMore ? 1 : 0;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Performance Lab'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('Naive')),
                    ButtonSegment(value: true, label: Text('Optimized')),
                  ],
                  selected: {_optimized},
                  onSelectionChanged: _loading ? null : (s) => _setMode(s.first),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(onPressed: _reset, child: const Text('Reset')),
                    ElevatedButton(
                      onPressed: _loading ? null : _startLoad,
                      child: const Text('Load items'),
                    ),
                    OutlinedButton(
                      onPressed: _refreshStats,
                      child: const Text('Refresh stats'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _statsCard(),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _items.isEmpty
                ? Center(child: Text(_loading ? 'Loading...' : 'Press "Load items".'))
                : ListView.builder(
                    controller: _scroll,
                    itemCount: _items.length + extraRow,
                    itemBuilder: (context, index) {
                      if (index == _items.length) {
                        return const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(child: CircularProgressIndicator()),
                        );
                      }
                      return _itemTile(_items[index]);
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
