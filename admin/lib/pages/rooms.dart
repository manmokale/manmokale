import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui.dart';
import 'user_detail.dart';

/// Rooms live right now, busiest first, with a way to end one.
class RoomsPage extends StatelessWidget {
  const RoomsPage({super.key, required this.api});
  final Api api;

  Future<List<Map<String, dynamic>>> _load() async {
    final d = await api.get('/v1/admin/rooms');
    return [
      for (final r in d['rooms'] ?? const []) Map<String, dynamic>.from(r),
    ];
  }

  String _fee(Map<String, dynamic> r) => switch (r['fee_kind']) {
    'once' => '${rupees(r['fee'] ?? 0)} to join',
    'minute' => '${rupees(r['fee'] ?? 0)}/min',
    _ => 'Free',
  };

  @override
  Widget build(BuildContext context) {
    return Loader<List<Map<String, dynamic>>>(
      load: _load,
      build: (context, rooms, reload) => ListView(
        padding: const EdgeInsets.all(24),
        children: [
          PageHeader(
            'Live rooms',
            trailing: IconButton(
              tooltip: 'Refresh',
              onPressed: reload,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ),
          if (rooms.isEmpty) const Empty('No live rooms'),
          for (final r in rooms)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                margin: EdgeInsets.zero,
                child: ListTile(
                  leading: Avatar(
                    r['host']?['name'] ?? '',
                    r['host']?['avatar_url'],
                  ),
                  title: Text(r['title'] ?? ''),
                  subtitle: Text(
                    [
                      'host ${r['host']?['name'] ?? ''}',
                      '${r['count'] ?? 0}/${r['max'] ?? 0} people',
                      _fee(r),
                      if (r['access'] == 'approval') 'approval only',
                      'started ${when(r['created_at'])}',
                    ].join('  ·  '),
                  ),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) =>
                          UserDetailPage(api: api, userId: r['host']['id']),
                    ),
                  ),
                  trailing: OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: C.red),
                    onPressed: () async {
                      if (!await confirmAction(
                        context,
                        'End “${r['title']}”?',
                        'Everyone in it is told Preetoo closed the room.',
                        action: 'End room',
                        danger: true,
                      )) {
                        return;
                      }
                      if (!context.mounted) return;
                      if (await run(
                        context,
                        () => api.post('/v1/admin/rooms/${r['id']}/end'),
                        'Room ended',
                      )) {
                        reload();
                      }
                    },
                    child: const Text('End'),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
