import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui.dart';

/// What used to need a config change and a deploy: the server's settings
/// (prices, limits, topics, themes, terms…) and the app's texts. Saved
/// changes are live at once.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.api});
  final Api api;

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 2,
    child: Column(
      children: [
        const Material(
          color: Colors.white,
          child: TabBar(
            tabs: [
              Tab(text: 'Settings'),
              Tab(text: 'App texts'),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            children: [
              _Sections(api: api),
              StringsTab(api: api),
            ],
          ),
        ),
      ],
    ),
  );
}

/// The setting sections, each opened in an editor.
class _Sections extends StatelessWidget {
  const _Sections({required this.api});
  final Api api;

  Future<List<Map<String, dynamic>>> _load() async {
    final d = await api.get('/v1/admin/settings');
    return [
      for (final s in d['sections'] ?? const []) Map<String, dynamic>.from(s),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Loader<List<Map<String, dynamic>>>(
      load: _load,
      build: (context, sections, reload) => ListView(
        padding: const EdgeInsets.all(24),
        children: [
          PageHeader(
            'Settings',
            trailing: IconButton(
              tooltip: 'Refresh',
              onPressed: reload,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ),
          const Padding(
            padding: EdgeInsets.only(bottom: 16),
            child: Text(
              'Changes go live as soon as you save. Passwords, keys and '
              'servers stay in the server config and are not shown here.',
              style: TextStyle(color: C.muted),
            ),
          ),
          for (final s in sections)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                margin: EdgeInsets.zero,
                child: ListTile(
                  title: Row(
                    children: [
                      Flexible(child: Text(s['title'] ?? s['key'])),
                      if (s['changed'] == true) ...[
                        const SizedBox(width: 8),
                        const Tag('Changed', color: C.violet),
                      ],
                    ],
                  ),
                  subtitle: Text(
                    [
                      s['about'] ?? '',
                      if (s['changed'] == true && (s['updated_by'] ?? '') != '')
                        'Last saved by ${s['updated_by']} ${when(s['updated_at'])}',
                    ].join('\n'),
                  ),
                  isThreeLine: s['changed'] == true,
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            SettingEditor(api: api, sectionKey: s['key']),
                      ),
                    );
                    reload();
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One section as YAML text: edit, save, or go back to the file's default.
class SettingEditor extends StatefulWidget {
  const SettingEditor({super.key, required this.api, required this.sectionKey});
  final Api api;
  final String sectionKey;

  @override
  State<SettingEditor> createState() => _SettingEditorState();
}

class _SettingEditorState extends State<SettingEditor> {
  final _text = TextEditingController();
  Map<String, dynamic>? _s;
  String _saved = '';
  String? _error;
  bool _busy = false;

  String get _path => '/v1/admin/settings/${widget.sectionKey}';

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = Map<String, dynamic>.from(await widget.api.get(_path));
      if (!mounted) return;
      setState(() {
        _s = d;
        _saved = d['value'] ?? '';
        _text.text = _saved;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Couldn’t load: $e');
    }
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.put(_path, {'value': _text.text});
      if (!mounted) return;
      setState(() => _saved = _text.text);
      toast(context, 'Saved: live now');
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _error = e.message.isEmpty ? e.code : e.message);
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reset() async {
    if (!await confirmAction(
      context,
      'Go back to the default?',
      'Your changes to ${_s?['title'] ?? 'this section'} are replaced by the '
          'default from the server’s files.',
      action: 'Reset',
      danger: true,
    )) {
      return;
    }
    if (!mounted) return;
    if (await run(
      context,
      () => widget.api.post('$_path/reset'),
      'Back to the default',
    )) {
      await _load();
    }
  }

  void _showDefault() => showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Default'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 480),
        child: SingleChildScrollView(
          child: SelectableText(
            _s?['default'] ?? '',
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('Close'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final dirty = s != null && _text.text != _saved;
    final isDefault = s != null && _saved == s['default'];
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (popped, _) async {
        if (popped) return;
        final nav = Navigator.of(context);
        if (await confirmAction(
          context,
          'Leave without saving?',
          'Your changes here are lost.',
          action: 'Leave',
        )) {
          nav.pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(s?['title'] ?? 'Setting'),
          actions: [
            if (s != null) ...[
              TextButton(
                onPressed: _showDefault,
                child: const Text('See default'),
              ),
              TextButton(
                onPressed: isDefault || _busy ? null : _reset,
                child: const Text('Reset to default'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: dirty && !_busy ? _save : null,
                child: const Text('Save'),
              ),
              const SizedBox(width: 16),
            ],
          ],
        ),
        body: s == null
            ? Center(
                child: _error == null
                    ? const CircularProgressIndicator()
                    : Text(_error!),
              )
            : ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  Text(
                    s['about'] ?? '',
                    style: const TextStyle(color: C.muted),
                  ),
                  if ((s['note'] ?? '') != '') ...[
                    const SizedBox(height: 8),
                    _Notice(Icons.info_outline_rounded, C.violet, s['note']),
                  ],
                  for (final l in s['locked'] ?? const [])
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: _Notice(
                        Icons.lock_outline_rounded,
                        C.amber,
                        'Fixed by the server: $l. A change to it here is ignored.',
                      ),
                    ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    _Notice(
                      Icons.error_outline_rounded,
                      C.red,
                      'Not saved: $_error',
                    ),
                  ],
                  const SizedBox(height: 16),
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: TextField(
                        controller: _text,
                        maxLines: null,
                        minLines: 12,
                        keyboardType: TextInputType.multiline,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 13.5,
                          height: 1.45,
                        ),
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.all(12),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'YAML: keep the indentation. Lines starting with # are notes. '
                    'Money is in paise (100 = ₹1, 1 coin = 50 paise); '
                    '_bps are hundredths of a percent (3000 = 30%); times '
                    'look like 30s, 5m or 720h.',
                    style: TextStyle(color: C.muted, fontSize: 12.5),
                  ),
                ],
              ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.icon, this.color, this.text);
  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

/// The app's texts in every app language: search, edit, reset.
class StringsTab extends StatefulWidget {
  const StringsTab({super.key, required this.api});
  final Api api;

  @override
  State<StringsTab> createState() => _StringsTabState();
}

class _StringsTabState extends State<StringsTab> {
  List<String> _langs = const [];
  List<Map<String, dynamic>> _all = const [];
  String _q = '';
  bool _changedOnly = false;
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final d = await widget.api.get('/v1/admin/strings');
      if (!mounted) return;
      setState(() {
        _langs = List<String>.from(d['languages'] ?? const []);
        _all = [
          for (final s in d['strings'] ?? const [])
            Map<String, dynamic>.from(s),
        ];
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
        });
      }
    }
  }

  List<Map<String, dynamic>> get _shown {
    final q = _q.trim().toLowerCase();
    return [
      for (final s in _all)
        if ((!_changedOnly || s['changed'] == true) &&
            (q.isEmpty ||
                (s['key'] as String).toLowerCase().contains(q) ||
                (s['values'] as Map).values.any(
                  (v) => '$v'.toLowerCase().contains(q),
                )))
          s,
    ];
  }

  Future<void> _edit(Map<String, dynamic> s) async {
    final values = Map<String, dynamic>.from(s['values']);
    final defaults = Map<String, dynamic>.from(s['defaults']);
    final ctrls = {
      for (final l in _langs) l: TextEditingController(text: values[l] ?? ''),
    };
    final action = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: SelectableText(
          s['key'],
          style: const TextStyle(fontFamily: 'monospace', fontSize: 16),
        ),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Keep {placeholders} as they are. An empty text uses the '
                  'first language’s.',
                  style: TextStyle(color: C.muted, fontSize: 12.5),
                ),
                for (final l in _langs) ...[
                  const SizedBox(height: 14),
                  TextField(
                    controller: ctrls[l],
                    maxLines: null,
                    decoration: InputDecoration(
                      labelText: l,
                      border: const OutlineInputBorder(),
                      helperText: (defaults[l] ?? '') != (values[l] ?? '')
                          ? 'Default: ${defaults[l] ?? ''}'
                          : null,
                      helperMaxLines: 4,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          if (s['changed'] == true)
            TextButton(
              onPressed: () => Navigator.pop(c, 'reset'),
              child: const Text('Reset to default'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, 'save'),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    final texts = {for (final l in _langs) l: ctrls[l]!.text};
    for (final c in ctrls.values) {
      c.dispose();
    }
    if (action == null || !mounted) return;
    final path = '/v1/admin/strings/${Uri.encodeComponent(s['key'])}';
    final ok = action == 'reset'
        ? await run(
            context,
            () => widget.api.post('$path/reset'),
            'Back to the default',
          )
        : await run(
            context,
            () => widget.api.put(path, {'values': texts}),
            'Saved: the app gets it on its next start',
          );
    if (ok) await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_all.isEmpty && _loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_all.isEmpty && _error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Couldn’t load: $_error'),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _load, child: const Text('Retry')),
          ],
        ),
      );
    }
    final shown = _shown;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded),
                    hintText: 'Search keys and texts',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => _q = v),
                ),
              ),
              const SizedBox(width: 12),
              FilterChip(
                label: const Text('Changed'),
                selected: _changedOnly,
                onSelected: (v) => setState(() => _changedOnly = v),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '${shown.length} of ${_all.length}',
              style: const TextStyle(color: C.muted, fontSize: 12.5),
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            itemCount: shown.length,
            itemBuilder: (context, i) {
              final s = shown[i];
              final values = s['values'] as Map;
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    dense: true,
                    title: Row(
                      children: [
                        Flexible(
                          child: Text(
                            s['key'],
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (s['changed'] == true) ...[
                          const SizedBox(width: 8),
                          const Tag('Changed', color: C.violet),
                        ],
                      ],
                    ),
                    subtitle: Text(
                      [
                        for (final l in _langs)
                          if ((values[l] ?? '') != '') '$l  ${values[l]}',
                      ].join('\n'),
                      maxLines: _langs.length * 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => _edit(s),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
