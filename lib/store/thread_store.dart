// Local store for the single thread: host frames (by key), the user's own
// messages, and the outbox of client frames waiting for `accepted`.
//
// Pure Dart on top of sqflite_common so tests can run it with sqflite_ffi.

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../protocol/frames.dart';

enum ItemType { deliver, approval, outgoing }

class ThreadItem {
  const ThreadItem({
    required this.id,
    required this.ord,
    required this.type,
    required this.at,
    required this.data,
    this.seq,
    this.approvalState,
    this.chosenButton,
    this.accepted = false,
    this.resolvedAt,
    this.dismissed = false,
  });

  /// `key` for host frames, `out:<clientId>` for the user's messages.
  final String id;

  /// Display order in the thread (insertion order; a resolved approval moves
  /// to the end so its trace shows up where it happened).
  final int ord;
  final ItemType type;
  final int? seq;
  final String at;
  final Map<String, dynamic> data;
  final ApprovalState? approvalState;

  /// Button the user picked on this deliver / approval (local only).
  final String? chosenButton;

  /// For outgoing items: the host confirmed it with `accepted`.
  final bool accepted;
  final String? resolvedAt;

  /// Approval the user put away by hand (no `approval-state` came, e.g. it
  /// was answered by text on another channel). Local only.
  final bool dismissed;

  DeliverFrame get deliver => DeliverFrame.fromJson(data);
  ApprovalFrame get approval => ApprovalFrame.fromJson(data);
  MessageFrame get outgoing => MessageFrame.fromJson(data);

  bool get isPendingApproval => type == ItemType.approval && approvalState == null && !dismissed && data.isNotEmpty;

  /// Local file paths of attachments the user sent (for previews), keyed by
  /// attachment id. Stored next to the frame under `_local`.
  Map<String, String> get localPaths =>
      (data['_local'] as Map?)?.map((k, v) => MapEntry(k as String, v as String)) ?? const {};

  DateTime? get time => DateTime.tryParse(resolvedAt ?? at)?.toLocal();

  ThreadItem copyWith({
    int? ord,
    Map<String, dynamic>? data,
    ApprovalState? approvalState,
    String? chosenButton,
    bool? accepted,
    String? resolvedAt,
    int? seq,
    String? at,
    bool? dismissed,
  }) =>
      ThreadItem(
        id: id,
        ord: ord ?? this.ord,
        type: type,
        at: at ?? this.at,
        data: data ?? this.data,
        seq: seq ?? this.seq,
        approvalState: approvalState ?? this.approvalState,
        chosenButton: chosenButton ?? this.chosenButton,
        accepted: accepted ?? this.accepted,
        resolvedAt: resolvedAt ?? this.resolvedAt,
        dismissed: dismissed ?? this.dismissed,
      );
}

/// What happened when a seq frame was written.
class ApplyResult {
  const ApplyResult({required this.item, required this.isNew});
  final ThreadItem item;

  /// First time this key was seen (false for updates and replays).
  final bool isNew;
}

class ThreadStore {
  ThreadStore._(this._db);

  final Database _db;
  final Map<String, ThreadItem> _items = {};
  final List<ClientFrame> _outbox = [];
  int _lastSeq = 0;
  int _nextOrd = 1;
  final Map<String, String> _meta = {};

  static const _schemaVersion = 1;

  static Future<ThreadStore> open(DatabaseFactory factory, String path) async {
    final db = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(version: _schemaVersion, onCreate: (db, _) => _create(db)),
    );
    final s = ThreadStore._(db);
    await s._load();
    return s;
  }

  static Future<void> _create(Database db) async {
    await db.execute('''
      CREATE TABLE items(
        id TEXT PRIMARY KEY,
        ord INTEGER NOT NULL,
        type TEXT NOT NULL,
        seq INTEGER,
        at TEXT NOT NULL,
        json TEXT NOT NULL,
        state TEXT,
        chosen TEXT,
        accepted INTEGER NOT NULL DEFAULT 0,
        resolved_at TEXT,
        dismissed INTEGER NOT NULL DEFAULT 0
      )''');
    await db.execute('CREATE INDEX items_ord ON items(ord)');
    await db.execute('CREATE TABLE outbox(client_id TEXT PRIMARY KEY, created INTEGER NOT NULL, json TEXT NOT NULL)');
    await db.execute('CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT NOT NULL)');
  }

  Future<void> _load() async {
    for (final r in await _db.query('meta')) {
      _meta[r['k'] as String] = r['v'] as String;
    }
    _lastSeq = int.tryParse(_meta['lastSeq'] ?? '') ?? 0;
    for (final r in await _db.query('items', orderBy: 'ord')) {
      final it = _rowToItem(r);
      _put(it);
      if (it.ord >= _nextOrd) _nextOrd = it.ord + 1;
    }
    for (final r in await _db.query('outbox', orderBy: 'created, rowid')) {
      final f = Frame.decode(r['json'] as String);
      if (f is ClientFrame) _outbox.add(f);
    }
  }

  String get path => _db.path;

  /// Read a consistent snapshot on attachment and resume. During normal
  /// operation only query the affected row plus the (small) pending queue.
  Future<void> refreshNative(String scope, {String? id}) async {
    final snapshot = await _db.transaction((tx) async {
      final meta = await tx.query('meta', where: id == null
          ? "k IN ('lastSeq','edge.scope') OR k LIKE 'call.handled.%'"
          : "k IN ('lastSeq','edge.scope')");
      if (!meta.any((row) => row['k'] == 'edge.scope' && row['v'] == scope)) return null;
      final rows = id == null
          ? await tx.query('items', orderBy: 'ord')
          : await tx.query('items', where: 'id=?', whereArgs: [id]);
      final pending = await tx.query('outbox', orderBy: 'created, rowid');
      return (meta, rows, pending);
    }, exclusive: false);
    if (snapshot == null || _meta['edge.scope'] != scope) return;
    final (meta, rows, pending) = snapshot;
    if (id == null) {
      _items.clear();
      _nextOrd = 1;
    }
    for (final r in rows) {
      final item = _rowToItem(r);
      _items[item.id] = item;
      if (item.ord >= _nextOrd) _nextOrd = item.ord + 1;
    }
    for (final r in meta) {
      _meta[r['k'] as String] = r['v'] as String;
    }
    _lastSeq = int.tryParse(_meta['lastSeq'] ?? '') ?? 0;
    _outbox
      ..clear()
      ..addAll(pending.map((r) => Frame.decode(r['json'] as String)).whereType<ClientFrame>());
    _changed();
  }

  Future<void> close() => _db.close();

  // ---- reads -------------------------------------------------------------

  /// Highest host `seq` written to this store; goes into `hello.lastSeq`.
  int get lastSeq => _lastSeq;

  // Sorted views are cached and rebuilt only after a write: the UI reads them
  // on every controller notification (typing, RTT, status), so re-sorting the
  // whole thread each time was O(n log n) per frame-ish event.
  int _revision = 0;
  int _cachedAt = -1;
  List<ThreadItem> _sorted = const [];
  List<ThreadItem> _thread = const [];
  List<ThreadItem> _pending = const [];

  /// Bumped on every item write; cheap equality key for selectors.
  int get revision => _revision;

  void _changed() => _revision++;

  void _put(ThreadItem it) {
    _items[it.id] = it;
    _changed();
  }

  void _ensureViews() {
    if (_cachedAt == _revision) return;
    _sorted = List.unmodifiable(_items.values.toList()..sort((a, b) => a.ord.compareTo(b.ord)));
    _thread = List.unmodifiable(_sorted.where(
        (i) => i.type != ItemType.approval || ((i.approvalState != null || i.dismissed) && i.data.isNotEmpty)));
    _pending = List.unmodifiable(_sorted.where((i) => i.isPendingApproval));
    _cachedAt = _revision;
  }

  List<ThreadItem> get items {
    _ensureViews();
    return _sorted;
  }

  ThreadItem? item(String id) => _items[id];

  /// Thread view: everything except approvals still waiting (those are pinned).
  List<ThreadItem> get threadItems {
    _ensureViews();
    return _thread;
  }

  List<ThreadItem> get pendingApprovals {
    _ensureViews();
    return _pending;
  }

  /// Client frames sent but not yet `accepted`, oldest first.
  List<ClientFrame> get outbox => List.unmodifiable(_outbox);

  String? meta(String k) => _meta[k];

  Future<void> setMeta(String k, String? v) async {
    if (v == null) {
      _meta.remove(k);
      await _db.delete('meta', where: 'k = ?', whereArgs: [k]);
    } else {
      _meta[k] = v;
      await _db.insert('meta', {'k': k, 'v': v}, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<void> updateMeta(Map<String, String?> fields) async {
    await _db.transaction((tx) async {
      for (final e in fields.entries) {
        if (e.value == null) {
          await tx.delete('meta', where: 'k=?', whereArgs: [e.key]);
        } else {
          await tx.insert('meta', {'k': e.key, 'v': e.value}, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
    });
    for (final e in fields.entries) {
      if (e.value == null) {
        _meta.remove(e.key);
      } else {
        _meta[e.key] = e.value!;
      }
    }
  }

  // ---- host frames -------------------------------------------------------

  /// Persists a deliver / approval / approval-state frame. Dedupes by `key`:
  /// a key seen before is updated in place. Raises [lastSeq] in the same
  /// transaction, so an `ack` sent after this returns is safe.
  Future<ApplyResult> applySeqFrame(SeqFrame f) async {
    final existing = _items[f.key];
    final now = clock.now().toUtc().toIso8601String();
    ThreadItem next;
    switch (f) {
      case DeliverFrame():
        next = existing == null
            ? ThreadItem(id: f.key, ord: _nextOrd++, type: ItemType.deliver, at: f.at, seq: f.seq, data: f.toJson())
            : existing.copyWith(data: f.toJson(), seq: f.seq, at: f.at);
      case ApprovalFrame():
        if (existing == null) {
          next = ThreadItem(id: f.key, ord: _nextOrd++, type: ItemType.approval, at: f.at, seq: f.seq, data: f.toJson());
        } else {
          // Keep a resolution we already know about; refresh the content.
          next = existing.copyWith(data: f.toJson(), seq: f.seq, at: f.at);
        }
      case ApprovalStateFrame():
        if (existing == null) {
          // State for an approval we never saw (withdrawn or pruned). Keep a
          // stub so a late copy of the approval doesn't get pinned again.
          next = ThreadItem(
            id: f.key,
            ord: _nextOrd++,
            type: ItemType.approval,
            at: now,
            seq: f.seq,
            data: const {},
            approvalState: f.state,
            resolvedAt: now,
          );
        } else if (existing.approvalState == null) {
          // Move the trace to the end of the thread, where it happened.
          next = existing.copyWith(approvalState: f.state, resolvedAt: now, ord: _nextOrd++);
        } else {
          next = existing.copyWith(approvalState: f.state);
        }
    }
    final newSeq = f.seq > _lastSeq ? f.seq : _lastSeq;
    await _db.transaction((txn) async {
      await txn.insert('items', _itemToRow(next), conflictAlgorithm: ConflictAlgorithm.replace);
      if (newSeq != _lastSeq) {
        await txn.insert('meta', {'k': 'lastSeq', 'v': '$newSeq'}, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
    _put(next);
    _lastSeq = newSeq;
    _meta['lastSeq'] = '$newSeq';
    return ApplyResult(item: next, isNew: existing == null);
  }

  /// The host's log is behind ours (e.g. it was reset). Lower lastSeq so the
  /// next hello asks for everything it still has.
  Future<void> resetLastSeq(int seq) async {
    _lastSeq = seq;
    await setMeta('lastSeq', '$seq');
  }

  // ---- client frames -----------------------------------------------------

  /// Records a user message in the thread and in the outbox.
  Future<ThreadItem> addOutgoing(MessageFrame m, {Map<String, String> localPaths = const {}}) async {
    final now = clock.now().toUtc().toIso8601String();
    final data = m.toJson();
    if (localPaths.isNotEmpty) data['_local'] = localPaths;
    final item = ThreadItem(id: 'out:${m.clientId}', ord: _nextOrd++, type: ItemType.outgoing, at: now, data: data);
    await _db.transaction((txn) async {
      await txn.insert('items', _itemToRow(item), conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.insert('outbox', {'client_id': m.clientId, 'created': clock.now().millisecondsSinceEpoch, 'json': m.encode()},
          conflictAlgorithm: ConflictAlgorithm.replace);
    });
    _put(item);
    _outbox.removeWhere((f) => f.clientId == m.clientId);
    _outbox.add(m);
    return item;
  }

  /// Queues an `action` and remembers which button was picked on [ActionFrame.key].
  Future<void> addAction(ActionFrame a) async {
    final target = _items[a.key];
    await _db.transaction((txn) async {
      await txn.insert('outbox', {'client_id': a.clientId, 'created': clock.now().millisecondsSinceEpoch, 'json': a.encode()},
          conflictAlgorithm: ConflictAlgorithm.replace);
      if (target != null) {
        await txn.update('items', {'chosen': a.buttonId}, where: 'id = ?', whereArgs: [a.key]);
      }
    });
    final current = _items[a.key];
    if (current != null) _put(current.copyWith(chosenButton: a.buttonId));
    _outbox.removeWhere((f) => f.clientId == a.clientId);
    _outbox.add(a);
  }

  /// `accepted` from the host: drop from the outbox, mark the message sent.
  /// Returns false if the clientId was unknown (already accepted).
  Future<bool> markAccepted(String clientId) async {
    final idx = _outbox.indexWhere((f) => f.clientId == clientId);
    final out = _items['out:$clientId'];
    if (idx < 0 && (out == null || out.accepted)) return false;
    await _db.transaction((txn) async {
      await txn.delete('outbox', where: 'client_id = ?', whereArgs: [clientId]);
      if (out != null) await txn.update('items', {'accepted': 1}, where: 'id = ?', whereArgs: ['out:$clientId']);
    });
    if (idx >= 0) _outbox.removeAt(idx);
    if (out != null) _put(out.copyWith(accepted: true));
    return true;
  }

  /// Unpins an approval locally ("已在别处处理"). A later `approval-state`
  /// still records the real outcome.
  Future<void> dismissApproval(String key) async {
    final it = _items[key];
    if (it == null || it.type != ItemType.approval || !it.isPendingApproval) return;
    final next = it.copyWith(dismissed: true, resolvedAt: clock.now().toUtc().toIso8601String(), ord: _nextOrd++);
    await _db.insert('items', _itemToRow(next), conflictAlgorithm: ConflictAlgorithm.replace);
    _put(next);
  }

  /// Wipes everything (unpair).
  Future<void> clear({bool keepAppearance = false}) async {
    await _db.transaction((txn) async {
      await txn.delete('items');
      await txn.delete('outbox');
      await txn.delete('meta', where: keepAppearance
          ? "k NOT GLOB 'pack.*' AND k NOT GLOB 'ui.sound.*' AND k NOT IN ('ui.theme','ui.display')"
          : null);
    });
    _items.clear();
    _changed();
    _outbox.clear();
    _meta.removeWhere((k, _) => !keepAppearance ||
        !(k.startsWith('pack.') || k.startsWith('ui.sound.') || k == 'ui.theme' || k == 'ui.display'));
    _lastSeq = 0;
    _nextOrd = 1;
  }

  // ---- rows --------------------------------------------------------------

  static Map<String, Object?> _itemToRow(ThreadItem i) => {
        'id': i.id,
        'ord': i.ord,
        'type': i.type.name,
        'seq': i.seq,
        'at': i.at,
        'json': jsonEncode(i.data),
        'state': i.approvalState == null ? null : approvalStateToWire(i.approvalState!),
        'chosen': i.chosenButton,
        'accepted': i.accepted ? 1 : 0,
        'resolved_at': i.resolvedAt,
        'dismissed': i.dismissed ? 1 : 0,
      };

  static ThreadItem _rowToItem(Map<String, Object?> r) => ThreadItem(
        id: r['id'] as String,
        ord: r['ord'] as int,
        type: ItemType.values.byName(r['type'] as String),
        seq: r['seq'] as int?,
        at: r['at'] as String,
        data: (jsonDecode(r['json'] as String) as Map).cast<String, dynamic>(),
        approvalState: approvalStateFromWire(r['state'] as String?),
        chosenButton: r['chosen'] as String?,
        accepted: (r['accepted'] as int? ?? 0) == 1,
        resolvedAt: r['resolved_at'] as String?,
        dismissed: (r['dismissed'] as int? ?? 0) == 1,
      );
}
