import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui.dart';
import 'reports.dart' show ReportCard;

/// One account: who they are, their numbers, reports against them and
/// their latest money movements, with suspend, ban and reactivate.
class UserDetailPage extends StatefulWidget {
  const UserDetailPage({super.key, required this.api, required this.userId});
  final Api api;
  final String userId;

  @override
  State<UserDetailPage> createState() => _UserDetailPageState();
}

class _UserDetailPageState extends State<UserDetailPage> {
  Future<Map<String, dynamic>> _load() async => Map<String, dynamic>.from(
    await widget.api.get('/v1/admin/users/${widget.userId}'),
  );

  Future<void> _setStatus(
    BuildContext context,
    String name,
    String status,
    VoidCallback reload,
  ) async {
    final (title, msg, danger) = switch (status) {
      'suspended' => (
        'Suspend $name?',
        'They are signed out at once and can’t sign in until you reactivate them.',
        true,
      ),
      'banned' => (
        'Ban $name?',
        'They are signed out at once and can’t sign in again. You can still reactivate them later.',
        true,
      ),
      _ => (
        'Reactivate $name?',
        'They can sign in and use Preetoo again.',
        false,
      ),
    };
    if (!await confirmAction(
      context,
      title,
      msg,
      action: status == 'active'
          ? 'Reactivate'
          : 'Yes, ${status == 'banned' ? 'ban' : 'suspend'}',
      danger: danger,
    )) {
      return;
    }
    if (!context.mounted) return;
    if (await run(
      context,
      () => widget.api.post('/v1/admin/users/${widget.userId}/status', {
        'status': status,
      }),
      'Status changed to $status',
    )) {
      reload();
    }
  }

  Future<void> _setAdmin(
    BuildContext context,
    String name,
    bool admin,
    VoidCallback reload,
  ) async {
    if (!await confirmAction(
      context,
      admin ? 'Make $name an admin?' : 'Remove $name as admin?',
      admin
          ? 'They can see everyone’s details, suspend and ban accounts, mark payouts paid and end rooms.'
          : 'They lose access to the admin app at once.',
      action: admin ? 'Make admin' : 'Remove admin',
      danger: admin,
    )) {
      return;
    }
    if (!context.mounted) return;
    if (await run(
      context,
      () => widget.api.post('/v1/admin/users/${widget.userId}/admin', {
        'admin': admin,
      }),
      admin ? '$name is now an admin' : '$name is no longer an admin',
    )) {
      reload();
    }
  }

  /// Asks the admin to type DELETE, then erases the account.
  Future<void> _delete(BuildContext context, String name) async {
    final typed = await askText(
      context,
      'Delete $name for good?',
      'Type DELETE to confirm',
      action: 'Delete account',
    );
    if (typed == null || !context.mounted) return;
    if (typed != 'DELETE') {
      toast(context, 'Not deleted: type DELETE in capitals');
      return;
    }
    final nav = Navigator.of(context);
    if (await run(
      context,
      () => widget.api.post('/v1/admin/users/${widget.userId}/delete', {
        'confirm': 'DELETE',
      }),
      '$name was deleted',
    )) {
      nav.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('User')),
      body: Loader<Map<String, dynamic>>(
        load: _load,
        build: (context, d, reload) {
          final u = Map<String, dynamic>.from(d['user']);
          final name = (u['display_name'] as String?)?.isNotEmpty == true
              ? u['display_name'] as String
              : '(no name yet)';
          final status = u['status'] as String? ?? '';
          final text = Theme.of(context).textTheme;
          final reports = [
            for (final r in d['reports'] ?? const [])
              Map<String, dynamic>.from(r),
          ];
          final ledger = [
            for (final e in d['ledger'] ?? const [])
              Map<String, dynamic>.from(e),
          ];
          Widget fact(String k, String v) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 150,
                  child: Text(k, style: const TextStyle(color: C.muted)),
                ),
                Expanded(child: SelectableText(v.isEmpty ? '–' : v)),
              ],
            ),
          );
          final talkMin = ((d['talk_seconds'] as num?) ?? 0) ~/ 60;
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Avatar(name, u['avatar_url'], size: 64),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      name,
                                      style: text.titleLarge?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Wrap(
                                      spacing: 6,
                                      children: [
                                        Tag(
                                          status,
                                          color: Tag.forStatus(status),
                                        ),
                                        if (u['online'] == true)
                                          const Tag('online', color: C.green),
                                        if (u['is_admin'] == true)
                                          const Tag('admin', color: C.violet),
                                        if (u['public_profile'] == true)
                                          const Tag('public profile'),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          if (status == 'deleted')
                            const Text(
                              'This account was deleted: their details and content are gone. Its calls, gifts and money records remain.',
                              style: TextStyle(color: C.muted),
                            )
                          else
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                if (status != 'active')
                                  FilledButton.icon(
                                    onPressed: () => _setStatus(
                                      context,
                                      name,
                                      'active',
                                      reload,
                                    ),
                                    icon: const Icon(
                                      Icons.check_circle_rounded,
                                    ),
                                    label: const Text('Reactivate'),
                                  ),
                                if (status != 'suspended')
                                  OutlinedButton.icon(
                                    onPressed: () => _setStatus(
                                      context,
                                      name,
                                      'suspended',
                                      reload,
                                    ),
                                    icon: const Icon(
                                      Icons.pause_circle_rounded,
                                    ),
                                    label: const Text('Suspend'),
                                  ),
                                if (status != 'banned')
                                  OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: C.red,
                                    ),
                                    onPressed: () => _setStatus(
                                      context,
                                      name,
                                      'banned',
                                      reload,
                                    ),
                                    icon: const Icon(Icons.block_rounded),
                                    label: const Text('Ban'),
                                  ),
                                if (u['is_admin'] == true)
                                  TextButton.icon(
                                    onPressed: () =>
                                        _setAdmin(context, name, false, reload),
                                    icon: const Icon(
                                      Icons.remove_moderator_rounded,
                                    ),
                                    label: const Text('Remove admin'),
                                  )
                                else if (status == 'active')
                                  TextButton.icon(
                                    onPressed: () =>
                                        _setAdmin(context, name, true, reload),
                                    icon: const Icon(
                                      Icons.admin_panel_settings_rounded,
                                    ),
                                    label: const Text('Make admin'),
                                  ),
                                // Admins lose their rights before they can go.
                                if (u['is_admin'] != true)
                                  TextButton.icon(
                                    style: TextButton.styleFrom(
                                      foregroundColor: C.red,
                                    ),
                                    onPressed: () => _delete(context, name),
                                    icon: const Icon(
                                      Icons.delete_forever_rounded,
                                    ),
                                    label: const Text('Delete account'),
                                  ),
                              ],
                            ),
                          const Divider(height: 32),
                          fact('User id', u['id'] ?? ''),
                          fact('Phone', u['phone'] ?? ''),
                          fact('Email', u['email'] ?? ''),
                          fact(
                            'Gender, age',
                            [
                              u['gender'] ?? '',
                              if ((u['age'] ?? 0) > 0) '${u['age']}',
                            ].where((s) => s.isNotEmpty).join(', '),
                          ),
                          fact('Joined', when(u['created_at'])),
                          fact('Intro', d['bio'] ?? ''),
                          fact(
                            'Languages',
                            (d['languages'] as List? ?? []).join(', '),
                          ),
                          fact(
                            'Topics',
                            (d['topics'] as List? ?? []).join(', '),
                          ),
                          fact(
                            'Call rates',
                            'voice ${rupees(d['rate_per_minute'] ?? 0)}/min · video ${rupees(d['video_rate_per_minute'] ?? 0)}/min',
                          ),
                          fact('Coins balance', rupees(u['balance'] ?? 0)),
                          fact('Earnings', rupees(u['earnings'] ?? 0)),
                          fact(
                            'Calls',
                            '${d['calls'] ?? 0} · $talkMin min talked',
                          ),
                          fact(
                            'Reports they made',
                            '${d['reports_made'] ?? 0}',
                          ),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 24, 4, 10),
                    child: Text(
                      'Reports against them (${reports.length})',
                      style: text.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (reports.isEmpty)
                    const Empty('No reports')
                  else
                    for (final r in reports)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: ReportCard(
                          api: widget.api,
                          report: r,
                          onChanged: reload,
                          showPeople: false,
                        ),
                      ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 24, 4, 10),
                    child: Text(
                      'Latest money movements',
                      style: text.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (ledger.isEmpty)
                    const Empty('None yet')
                  else
                    Card(
                      margin: EdgeInsets.zero,
                      child: Column(
                        children: [
                          for (final e in ledger)
                            ListTile(
                              dense: true,
                              title: Text('${e['kind']}'.replaceAll('_', ' ')),
                              subtitle: Text(
                                '${e['wallet']} wallet · ${when(e['created_at'])}',
                              ),
                              trailing: Text(
                                rupees(e['amount'] ?? 0),
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: ((e['amount'] as num?) ?? 0) < 0
                                      ? C.red
                                      : C.green,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
