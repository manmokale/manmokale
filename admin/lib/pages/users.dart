import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui.dart';
import 'user_detail.dart';

/// Find people by name, phone, email or id; filter by status or reports.
class UsersPage extends StatefulWidget {
  const UsersPage({super.key, required this.api});
  final Api api;

  @override
  State<UsersPage> createState() => _UsersPageState();
}

class _UsersPageState extends State<UsersPage> {
  String _q = '';
  String _status = '';
  bool _reported = false;
  Timer? _debounce;
  late Future<List<Map<String, dynamic>>> Function() _load = _makeLoad();

  Future<List<Map<String, dynamic>>> Function() _makeLoad() {
    final q = Uri(
      queryParameters: {
        if (_q.isNotEmpty) 'q': _q,
        if (_status.isNotEmpty) 'status': _status,
        if (_reported) 'reported': '1',
      },
    ).query;
    return () async {
      final d = await widget.api.get('/v1/admin/users?$q');
      return [
        for (final u in d['users'] ?? const []) Map<String, dynamic>.from(u),
      ];
    };
  }

  void _refilter() => setState(() => _load = _makeLoad());

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PageHeader('Users'),
          TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search_rounded),
              hintText: 'Name, phone, email or user id',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (v) {
              _debounce?.cancel();
              _debounce = Timer(const Duration(milliseconds: 350), () {
                _q = v.trim();
                _refilter();
              });
            },
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (v, label) in [
                ('', 'All'),
                ('active', 'Active'),
                ('suspended', 'Suspended'),
                ('banned', 'Banned'),
                ('deleted', 'Deleted'),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _status == v,
                  onSelected: (_) {
                    _status = v;
                    _refilter();
                  },
                ),
              FilterChip(
                label: const Text('With open reports'),
                selected: _reported,
                onSelected: (on) {
                  _reported = on;
                  _refilter();
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: Loader<List<Map<String, dynamic>>>(
              load: _load,
              build: (context, users, reload) {
                if (users.isEmpty) return const Empty('No one matches');
                return ListView.separated(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: users.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, i) => UserTile(
                    user: users[i],
                    onTap: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => UserDetailPage(
                            api: widget.api,
                            userId: users[i]['id'],
                          ),
                        ),
                      );
                      reload();
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class UserTile extends StatelessWidget {
  const UserTile({super.key, required this.user, required this.onTap});
  final Map<String, dynamic> user;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final u = user;
    final name = (u['display_name'] as String?)?.isNotEmpty == true
        ? u['display_name'] as String
        : '(no name yet)';
    final contact = [
      if ((u['phone'] ?? '') != '') u['phone'],
      if ((u['email'] ?? '') != '') u['email'],
    ].join(' · ');
    final reports = (u['open_reports'] as num?)?.toInt() ?? 0;
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        onTap: onTap,
        leading: Avatar(name, u['avatar_url']),
        title: Row(
          children: [
            Flexible(child: Text(name, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 8),
            if (u['online'] == true) const Tag('online', color: C.green),
            if (u['is_admin'] == true) ...[
              const SizedBox(width: 4),
              const Tag('admin', color: C.violet),
            ],
          ],
        ),
        subtitle: Text(
          [
            contact,
            [
              if ((u['gender'] ?? '') != '') u['gender'],
              if ((u['age'] ?? 0) > 0) '${u['age']}',
            ].join(', '),
            'joined ${when(u['created_at'])}',
          ].where((s) => s.isNotEmpty).join('  ·  '),
        ),
        trailing: Wrap(
          spacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (reports > 0)
              Tag('$reports report${reports == 1 ? '' : 's'}', color: C.red),
            Tag(u['status'] ?? '', color: Tag.forStatus(u['status'] ?? '')),
          ],
        ),
      ),
    );
  }
}
