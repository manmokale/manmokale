import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui.dart';
import 'user_detail.dart';

/// Reports people made about each other; open ones first by default.
class ReportsPage extends StatefulWidget {
  const ReportsPage({super.key, required this.api});
  final Api api;

  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<ReportsPage> {
  String _status = 'open';
  late Future<List<Map<String, dynamic>>> Function() _load = _makeLoad();

  Future<List<Map<String, dynamic>>> Function() _makeLoad() {
    final s = _status;
    return () async {
      final d = await widget.api.get('/v1/admin/reports?status=$s');
      return [
        for (final r in d['reports'] ?? const []) Map<String, dynamic>.from(r),
      ];
    };
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PageHeader('Reports'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in [
                'open',
                'reviewed',
                'actioned',
                'dismissed',
                'all',
              ])
                ChoiceChip(
                  label: Text(s[0].toUpperCase() + s.substring(1)),
                  selected: _status == s,
                  onSelected: (_) => setState(() {
                    _status = s;
                    _load = _makeLoad();
                  }),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: Loader<List<Map<String, dynamic>>>(
              load: _load,
              build: (context, reports, reload) {
                if (reports.isEmpty) return const Empty('No reports here');
                return ListView.separated(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: reports.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, i) => ReportCard(
                    api: widget.api,
                    report: reports[i],
                    onChanged: reload,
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

/// One report, with buttons to mark what was done about it.
class ReportCard extends StatelessWidget {
  const ReportCard({
    super.key,
    required this.api,
    required this.report,
    required this.onChanged,
    this.showPeople = true,
  });
  final Api api;
  final Map<String, dynamic> report;
  final VoidCallback onChanged;

  /// Off on a user's own page, where it's clear who was reported.
  final bool showPeople;

  Future<void> _set(BuildContext context, String status) async {
    if (await run(
      context,
      () => api.post('/v1/admin/reports/${report['id']}', {'status': status}),
      'Report marked $status',
    )) {
      onChanged();
    }
  }

  void _open(BuildContext context, String id) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => UserDetailPage(api: api, userId: id),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final r = report;
    final status = r['status'] as String? ?? '';
    final text = Theme.of(context).textTheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Tag(status, color: Tag.forStatus(status)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${r['reason']}'.replaceAll('_', ' '),
                    style: text.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  when(r['created_at']),
                  style: const TextStyle(color: C.muted),
                ),
              ],
            ),
            if (showPeople) ...[
              const SizedBox(height: 8),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => _open(context, r['reporter_id']),
                    child: Text(r['reporter_name'] ?? ''),
                  ),
                  const Text('reported', style: TextStyle(color: C.muted)),
                  TextButton(
                    onPressed: () => _open(context, r['reported_id']),
                    child: Text(
                      r['reported_name'] ?? '',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ] else ...[
              const SizedBox(height: 4),
              Text(
                'by ${r['reporter_name'] ?? ''}',
                style: const TextStyle(color: C.muted),
              ),
            ],
            if ((r['details'] ?? '') != '') ...[
              const SizedBox(height: 6),
              Text('“${r['details']}”'),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (s, label) in [
                  ('reviewed', 'Reviewed'),
                  ('actioned', 'Action taken'),
                  ('dismissed', 'Dismiss'),
                  ('open', 'Reopen'),
                ])
                  if (s != status)
                    OutlinedButton(
                      onPressed: () => _set(context, s),
                      child: Text(label),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
