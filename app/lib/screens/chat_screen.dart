import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'person_screen.dart';

import '../services/call_service.dart';
import '../services/friends.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../theme.dart';
import '../services/wallet.dart';
import '../widgets/call_overlay.dart';
import '../widgets/paid_call.dart';
import '../widgets/fancy.dart';
import '../widgets/gift_sheet.dart';
import 'wallet_screen.dart';
import '../widgets/shimmer.dart';

/// Text chat with one friend.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.friendId, this.onClose});
  final String friendId;

  /// Set when the chat is a pane beside the friends list (wide screens):
  /// called instead of popping a page, and there is no back button.
  final VoidCallback? onClose;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  late final FriendsService _fs;
  bool _loadingOlder = false;

  @override
  void initState() {
    super.initState();
    _fs = context.read<FriendsService>();
    _fs.openChat = widget.friendId;
    _scroll.addListener(_maybeLoadOlder);
    _load();
  }

  Future<void> _load() async {
    final i18n = context.read<I18n>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _fs.loadMessages(widget.friendId);
      await _fs.markRead(widget.friendId);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  // The list is reversed: the top (older messages) is the max extent.
  Future<void> _maybeLoadOlder() async {
    if (_loadingOlder || !_fs.hasMore(widget.friendId)) return;
    if (_scroll.position.pixels < _scroll.position.maxScrollExtent - 200) {
      return;
    }
    _loadingOlder = true;
    try {
      await _fs.loadMessages(widget.friendId, older: true);
    } catch (_) {}
    _loadingOlder = false;
  }

  @override
  void dispose() {
    if (_fs.openChat == widget.friendId) _fs.openChat = null;
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send() {
    final body = _input.text.trim();
    if (body.isEmpty) return;
    _input.clear();
    _fs.send(widget.friendId, body, me: context.read<Session>().me!.id);
    if (_scroll.hasClients) {
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  Future<void> _pickGift() async {
    final i18n = context.read<I18n>();
    final wallet = context.read<WalletService>();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final id = await showGiftSheet(context);
    if (id == null || !mounted) return;
    final g = wallet.gift(id);
    if (g != null && wallet.balance < g.price) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(i18n.t('gift_insufficient_balance')),
          action: SnackBarAction(
            label: i18n.t('add_money'),
            onPressed: () => nav.push(
              MaterialPageRoute(builder: (_) => const WalletScreen()),
            ),
          ),
        ),
      );
      return;
    }
    try {
      await _fs.sendGift(widget.friendId, id);
      wallet.refresh().catchError((_) {});
      if (_scroll.hasClients) {
        _scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  Future<void> _menu(String v, Friend f) async {
    final i18n = context.read<I18n>();
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final session = context.read<Session>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(
          v == 'unfriend'
              ? i18n.t('unfriend_confirm', {'name': f.person.name})
              : '${i18n.t('block')} ${f.person.name}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(i18n.t('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(i18n.t(v == 'unfriend' ? 'unfriend' : 'block')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      if (v == 'block') {
        await session.block(f.person.id);
        messenger.showSnackBar(SnackBar(content: Text(i18n.t('blocked'))));
      }
      await _fs.remove(f.person.id);
      if (widget.onClose != null) {
        widget.onClose!();
      } else {
        nav.pop();
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    }
  }

  /// Calls the friend directly, or says why that isn't possible now.
  void _call(Friend f, {bool video = false}) {
    final calls = context.read<CallService>();
    final i18n = context.read<I18n>();
    if (calls.busy) {
      CallUi.open(); // already on a call or searching: go back to it
      return;
    }
    if (!f.online || !f.callsOpen) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            f.online
                ? i18n.t('call_unavailable', {'name': f.person.name})
                : i18n.t('ring_offline'),
          ),
        ),
      );
      return;
    }
    startDirectCall(context, f.person.peer, video: video);
  }

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final fs = context.watch<FriendsService>();
    final f = fs.friend(widget.friendId);
    final me = context.read<Session>().me!.id;
    final msgs = fs.threads[widget.friendId] ?? const <ChatMsg>[];
    final text = Theme.of(context).textTheme;

    if (f == null) {
      return Scaffold(
        appBar: AppBar(automaticallyImplyLeading: widget.onClose == null),
        body: Center(
          child: fs.loaded ? Text(i18n.t('not_friends')) : const BoneChat(),
        ),
      );
    }

    // Last message of mine the friend has read: shows "Seen" under it.
    int? seenId;
    for (final m in msgs.reversed) {
      if (m.from == me && m.readAt != null) {
        seenId = m.id;
        break;
      }
    }

    // Inside the desktop Friends page: let the pane's tint show through.
    final embedded = widget.onClose != null;
    return Scaffold(
      backgroundColor: embedded ? Colors.transparent : null,
      appBar: AppBar(
        backgroundColor: embedded ? Colors.white.withValues(alpha: 0.6) : null,
        surfaceTintColor: embedded ? Colors.transparent : null,
        automaticallyImplyLeading: widget.onClose == null,
        titleSpacing: widget.onClose == null ? 0 : 16,
        // Tap the name or photo for their profile and stories.
        title: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) =>
                  PersonScreen(userId: f.person.id, name: f.person.name),
            ),
          ),
          child: Row(
            children: [
              GradientAvatar(
                name: f.person.name,
                size: 40,
                ring: false,
                imageUrl: f.person.avatarUrl,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      f.person.name,
                      style: text.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      i18n.t(f.online ? 'online' : 'offline'),
                      style: text.bodySmall?.copyWith(
                        color: f.online
                            ? const Color(0xFF12A37A)
                            : AppColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          _CallAction(
            available: f.online && f.callsOpen,
            tooltip: f.online && f.callsOpen
                ? (f.person.rate > 0
                      ? i18n.t('call_rate', {
                          'amount': context.read<WalletService>().format(
                            f.person.rate,
                          ),
                        })
                      : i18n.t('call_friend'))
                : i18n.t('call_unavailable', {'name': f.person.name}),
            onTap: () => _call(f),
          ),
          if (f.person.videoCalls) ...[
            const SizedBox(width: 6),
            _CallAction(
              icon: Icons.videocam_rounded,
              available: f.online && f.callsOpen,
              tooltip: f.online && f.callsOpen
                  ? (f.person.videoRate > 0
                        ? i18n.t('video_call_rate', {
                            'amount': context.read<WalletService>().format(
                              f.person.videoRate,
                            ),
                          })
                        : i18n.t('video_call_free'))
                  : i18n.t('call_unavailable', {'name': f.person.name}),
              onTap: () => _call(f, video: true),
            ),
          ],
          PopupMenuButton<String>(
            onSelected: (v) => _menu(v, f),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'unfriend', child: Text(i18n.t('unfriend'))),
              PopupMenuItem(value: 'block', child: Text(i18n.t('block'))),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: fs.threads[widget.friendId] == null
                ? const BoneChat()
                : msgs.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          GradientAvatar(
                            name: f.person.name,
                            size: 90,
                            imageUrl: f.person.avatarUrl,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            i18n.t('now_friends', {'name': f.person.name}),
                            textAlign: TextAlign.center,
                            style: text.titleMedium,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            i18n.t('say_hi', {'name': f.person.name}),
                            style: text.bodyMedium?.copyWith(
                              color: AppColors.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                    itemCount: msgs.length,
                    itemBuilder: (_, i) {
                      final m = msgs[msgs.length - 1 - i];
                      final mine = m.from == me;
                      final prev = i + 1 < msgs.length
                          ? msgs[msgs.length - 2 - i]
                          : null;
                      final newDay =
                          prev == null ||
                          prev.createdAt.day != m.createdAt.day ||
                          prev.createdAt.month != m.createdAt.month;
                      return Column(
                        children: [
                          if (newDay) _DayChip(m.createdAt),
                          if (m.gift != null)
                            _GiftBubble(m: m, mine: mine, name: f.person.name)
                          else
                            _Bubble(
                              m: m,
                              mine: mine,
                              seen: m.id == seenId,
                              seenLabel: i18n.t('chat_seen'),
                              onRetry: m.failed
                                  ? () => fs.retry(widget.friendId, m)
                                  : null,
                            ),
                        ],
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 8, 10),
              child: Row(
                children: [
                  IconButton(
                    tooltip: i18n.t('send_gift'),
                    onPressed: _pickGift,
                    icon: const Icon(
                      Icons.card_giftcard_rounded,
                      color: Color(0xFFFF8A65),
                    ),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _input,
                      minLines: 1,
                      maxLines: 5,
                      maxLength: 1000,
                      textCapitalization: TextCapitalization.sentences,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                        hintText: i18n.t('chat_hint'),
                        counterText: '',
                        filled: true,
                        fillColor: Colors.white,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(26),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    decoration: const BoxDecoration(
                      gradient: AppColors.brand,
                      shape: BoxShape.circle,
                    ),
                    child: IconButton(
                      tooltip: i18n.t('chat_hint'),
                      onPressed: _send,
                      icon: const Icon(Icons.send_rounded, color: Colors.white),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A gift in the chat: big emoji on a warm card.
class _GiftBubble extends StatelessWidget {
  const _GiftBubble({required this.m, required this.mine, required this.name});
  final ChatMsg m;
  final bool mine;
  final String name;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.read<WalletService>();
    final g = m.gift!;
    final giftName = '${i18n.t('gift_${g['gift_id']}')} ${g['emoji']}';
    final title = mine
        ? i18n.t('gift_sent_banner', {'gift': giftName})
        : i18n.t('gift_received_banner', {'name': name, 'gift': giftName});
    final sub = mine
        ? wallet.format((g['price'] as num).toInt())
        : i18n.t('gift_chat_earned', {
            'amount': wallet.format((g['price'] as num).toInt()),
          });
    final time =
        '${m.createdAt.hour.toString().padLeft(2, '0')}:${m.createdAt.minute.toString().padLeft(2, '0')}';
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 260),
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFFFFE7A8), Color(0xFFFFC2A8)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFFFFB04D).withValues(alpha: 0.3),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${g['emoji']}', style: const TextStyle(fontSize: 52)),
            const SizedBox(height: 4),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.ink,
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              sub,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Color(0xFFB25A1E),
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              time,
              style: const TextStyle(color: AppColors.muted, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}

class _DayChip extends StatelessWidget {
  const _DayChip(this.at);
  final DateTime at;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Text(
      '${at.day}/${at.month}/${at.year}',
      style: const TextStyle(color: AppColors.muted, fontSize: 12),
    ),
  );
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.m,
    required this.mine,
    required this.seen,
    required this.seenLabel,
    this.onRetry,
  });
  final ChatMsg m;
  final bool mine, seen;
  final String seenLabel;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final time =
        '${m.createdAt.hour.toString().padLeft(2, '0')}:${m.createdAt.minute.toString().padLeft(2, '0')}';
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onTap: onRetry,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.75,
          ),
          margin: const EdgeInsets.symmetric(vertical: 3),
          padding: const EdgeInsets.fromLTRB(14, 9, 14, 7),
          decoration: BoxDecoration(
            gradient: mine ? AppColors.brand : null,
            color: mine ? null : Colors.white,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(mine ? 18 : 4),
              bottomRight: Radius.circular(mine ? 4 : 18),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.05),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                m.body,
                style: TextStyle(
                  color: mine ? Colors.white : AppColors.ink,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (seen) ...[
                    Text(
                      seenLabel,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    time,
                    style: TextStyle(
                      color: mine ? Colors.white70 : AppColors.muted,
                      fontSize: 11,
                    ),
                  ),
                  if (mine) ...[
                    const SizedBox(width: 4),
                    Icon(
                      m.failed
                          ? Icons.error_outline_rounded
                          : m.pending
                          ? Icons.schedule_rounded
                          : m.readAt != null
                          ? Icons.done_all_rounded
                          : Icons.done_rounded,
                      size: 14,
                      color: m.failed ? Colors.amberAccent : Colors.white70,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Phone button in the chat header: bright when the friend takes calls now.
class _CallAction extends StatelessWidget {
  const _CallAction({
    this.icon = Icons.call_rounded,
    required this.available,
    required this.tooltip,
    required this.onTap,
  });
  final IconData icon;
  final bool available;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Ink(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: available ? AppColors.brand : null,
            color: available ? null : AppColors.muted.withValues(alpha: 0.12),
          ),
          child: Icon(
            icon,
            size: 20,
            color: available ? Colors.white : AppColors.muted,
          ),
        ),
      ),
    );
  }
}
