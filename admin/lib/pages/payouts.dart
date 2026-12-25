import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui.dart';
import 'user_detail.dart';

/// Withdrawals to pay by hand over UPI: mark processing, paid (with the
/// transfer reference) or failed (the money goes back to their earnings).
class PayoutsPage extends StatefulWidget {
  const PayoutsPage({super.key, required this.api});
  final Api api;

  @override
  State<PayoutsPage> createState() => _PayoutsPageState();
}

class _PayoutsPageState extends State<PayoutsPage> {
  String _status = '';
  late Future<List<Map<String, dynamic>>> Function() _load = _makeLoad();

  Future<List<Map<String, dynamic>>> Function() _makeLoad() {
    final s = _status;
    return () async {
      final d = await widget.api.get(
        '/v1/admin/payouts${s.isEmpty ? '' : '?status=$s'}',
      );
      return [
        for (final p in d['payouts'] ?? const []) Map<String, dynamic>.from(p),
      ];
    };
  }

  Future<void> _set(
    BuildContext context,
    Map<String, dynamic> p,
    String status,
    VoidCallback reload,
  ) async {
    final body = <String, dynamic>{'status': status};
    if (status == 'paid') {
      final ref = await askText(
        context,
        'Paid ${rupees(p['amount'] ?? 0)} to ${p['upi_id']}?',
        'UPI transfer reference (UTR)',
        action: 'Mark paid',
      );
      if (ref == null) return;
      body['reference'] = ref;
    } else if (status == 'failed') {
      final note = await askText(
        context,
        'Mark as failed?',
        'Why (the person sees this)',
        action: 'Mark failed',
      );
      if (note == null) return;
      body['note'] = note;
    }
    if (!context.mounted) return;
    if (await run(
      context,
      () => widget.api.post('/v1/admin/payouts/${p['id']}', body),
      'Withdrawal marked $status',
    )) {
      reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PageHeader('Payouts'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (s, label) in [
                ('', 'To pay'),
                ('requested', 'Requested'),
                ('processing', 'Processing'),
                ('paid', 'Paid'),
                ('failed', 'Failed'),
                ('cancelled', 'Cancelled'),
              ])
                ChoiceChip(
                  label: Text(label),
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
              build: (context, payouts, reload) {
                if (payouts.isEmpty) return const Empty('Nothing here');
                final total = payouts.fold<num>(
                  0,
                  (a, p) => a + ((p['amount'] as num?) ?? 0),
                );
                return ListView(
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8, left: 4),
                      child: Text(
                        '${payouts.length} withdrawal${payouts.length == 1 ? '' : 's'} · ${rupees(total)}',
                        style: const TextStyle(color: C.muted),
                      ),
                    ),
                    for (final p in payouts)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Card(
                          margin: EdgeInsets.zero,
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Text(
                                      rupees(p['amount'] ?? 0),
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleLarge
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                    const SizedBox(width: 12),
                                    Tag(
                                      p['status'] ?? '',
                                      color: Tag.forStatus(p['status'] ?? ''),
                                    ),
                                    const Spacer(),
                                    Text(
                                      when(p['requested_at']),
                                      style: const TextStyle(color: C.muted),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    const Text(
                                      'UPI ',
                                      style: TextStyle(color: C.muted),
                                    ),
                                    SelectableText(
                                      p['upi_id'] ?? '',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    padding: EdgeInsets.zero,
                                  ),
                                  onPressed: () => Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) => UserDetailPage(
                                        api: widget.api,
                                        userId: p['user_id'],
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    [
                                      p['display_name'],
                                      p['phone'],
                                    ].where((s) => (s ?? '') != '').join(' · '),
                                  ),
                                ),
                                if ((p['reference'] ?? '') != '')
                                  Text('Reference: ${p['reference']}'),
                                if ((p['note'] ?? '') != '')
                                  Text('Note: ${p['note']}'),
                                if (p['status'] == 'requested' ||
                                    p['status'] == 'processing') ...[
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      if (p['status'] == 'requested')
                                        OutlinedButton(
                                          onPressed: () => _set(
                                            context,
                                            p,
                                            'processing',
                                            reload,
                                          ),
                                          child: const Text('Processing'),
                                        ),
                                      FilledButton(
                                        onPressed: () =>
                                            _set(context, p, 'paid', reload),
                                        child: const Text('Mark paid'),
                                      ),
                                      OutlinedButton(
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: C.red,
                                        ),
                                        onPressed: () =>
                                            _set(context, p, 'failed', reload),
                                        child: const Text('Failed'),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
