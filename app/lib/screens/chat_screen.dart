import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';

import 'person_screen.dart';

import '../services/api.dart';
import '../services/call_service.dart';
import '../services/friends.dart';
import '../services/i18n.dart';
import '../services/session.dart';
import '../theme.dart';
import '../services/wallet.dart';
import '../widgets/call_overlay.dart';
import '../widgets/chat_media.dart';
import '../widgets/confirm.dart';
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

  // Voice note being recorded.
  AudioRecorder? _recorder;
  bool _recording = false;
  DateTime? _recStart;
  Timer? _recTick;
  String _recName = 'voice.m4a';

  /// Longest voice note; recording stops and sends itself here.
  static const _maxVoice = Duration(minutes: 5);

  /// Biggest video the server takes (config storage.max_media_bytes).
  static const _maxVideoBytes = 50 << 20;

  /// Price the voice note being recorded will have (0 = free).
  int _voicePrice = 0;

  /// Paid media I'm paying for right now (message ids).
  final Set<int> _unlocking = {};
  StreamSubscription? _events;

  @override
  void initState() {
    super.initState();
    _fs = context.read<FriendsService>();
    _fs.openChat = widget.friendId;
    _scroll.addListener(_maybeLoadOlder);
    // The send button turns into a mic when there's nothing typed.
    _input.addListener(_typed);
    _events = _fs.events.listen(_onEvent);
    _load();
  }

  /// This friend paid to open my media: say what I earned.
  void _onEvent(Map<String, dynamic> e) {
    if (!mounted ||
        e['type'] != 'chat.media_unlocked' ||
        e['user_id'] != widget.friendId) {
      return;
    }
    final i18n = context.read<I18n>();
    final wallet = context.read<WalletService>();
    final f = _fs.friend(widget.friendId);
    wallet.refresh().catchError((_) {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          i18n.t('media_unlocked_toast', {
            'name': f?.person.name ?? '',
            'kind': i18n.t('media_kind_${e['kind'] ?? 'image'}'),
            'amount': wallet.format((e['price'] as num?)?.toInt() ?? 0),
            'net': wallet.format((e['net'] as num?)?.toInt() ?? 0),
          }),
        ),
      ),
    );
  }

  /// Pays to open their paid photo, video or voice note, after asking.
  Future<void> _unlock(ChatMsg m) async {
    final i18n = context.read<I18n>();
    final wallet = context.read<WalletService>();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    final amount = wallet.format(m.price);
    if (wallet.loaded && wallet.balance < m.price) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(i18n.t('media_insufficient')),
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
    if (!await confirm(
      context,
      i18n.t('media_unlock_confirm', {
        'amount': amount,
        'kind': i18n.t('media_kind_${m.mediaKind ?? 'image'}'),
      }),
      action: i18n.t('media_unlock_pay', {'amount': amount}),
      keepKey: 'cancel',
    )) {
      return;
    }
    setState(() => _unlocking.add(m.id));
    try {
      await _fs.unlockMedia(widget.friendId, m);
      wallet.refresh().catchError((_) {});
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
    } finally {
      if (mounted) setState(() => _unlocking.remove(m.id));
    }
  }

  bool _hasText = false;
  void _typed() {
    final has = _input.text.trim().isNotEmpty;
    if (has != _hasText) setState(() => _hasText = has);
  }

  // Runs from initState, so the messenger is looked up only after the
  // await: inherited widgets can't be read before initState completes.
  Future<void> _load() async {
    final i18n = context.read<I18n>();
    try {
      await _fs.loadMessages(widget.friendId);
      await _fs.markRead(widget.friendId);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(i18n.error(e))));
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
    _recTick?.cancel();
    _recorder?.dispose();
    _events?.cancel();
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

  void _toBottom() {
    if (_scroll.hasClients) {
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  void _say(String key) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(context.read<I18n>().t(key))));
  }

  /// The paperclip: a photo or video, from the gallery or the camera.
  Future<void> _attach() async {
    final i18n = context.read<I18n>();
    final wallet = context.read<WalletService>();
    var price = 0;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      // As tall as its content (prices and four choices are more than the
      // default half screen), and scrollable on a small screen.
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (ctx, setSheet) => SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Charge to view: the friend pays this once to open it.
                if (wallet.mediaEnabled && wallet.mediaPrices.isNotEmpty)
                  _PricePicker(
                    title: i18n.t('media_charge'),
                    freeLabel: i18n.t('media_free'),
                    hint: price > 0
                        ? i18n.t('media_price_hint', {
                            'net': wallet.format(wallet.mediaNet(price)),
                          })
                        : null,
                    prices: wallet.mediaPrices,
                    format: wallet.format,
                    value: price,
                    onChanged: (p) => setSheet(() => price = p),
                  ),
                for (final (v, icon, label) in [
                  ('photo', Icons.photo_library_rounded, 'attach_photo'),
                  ('camera', Icons.photo_camera_rounded, 'attach_camera'),
                  ('video', Icons.video_library_rounded, 'attach_video'),
                  ('record', Icons.videocam_rounded, 'attach_record_video'),
                ])
                  ListTile(
                    leading: Icon(icon, color: AppColors.violet),
                    title: Text(i18n.t(label)),
                    onTap: () => Navigator.pop(ctx, v),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    try {
      if (choice == 'photo' || choice == 'camera') {
        await _sendPhoto(
          choice == 'photo' ? ImageSource.gallery : ImageSource.camera,
          price,
        );
      } else {
        await _sendVideo(
          choice == 'video' ? ImageSource.gallery : ImageSource.camera,
          price,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(i18n.error(e))));
      }
    }
  }

  Future<void> _sendPhoto(ImageSource source, int price) async {
    final me = context.read<Session>().me!.id;
    // Resized on the phone: sharp on screen, quick to send.
    final file = await ImagePicker().pickImage(
      source: source,
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 85,
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    var w = 0, h = 0;
    try {
      final im = await decodeImageFromList(bytes);
      w = im.width;
      h = im.height;
      im.dispose();
    } catch (_) {}
    _fs.sendMedia(
      widget.friendId,
      me: me,
      kind: 'image',
      bytes: bytes,
      filename: file.name.isEmpty ? 'photo.jpg' : file.name,
      width: w,
      height: h,
      price: price,
    );
    _toBottom();
  }

  Future<void> _sendVideo(ImageSource source, int price) async {
    final me = context.read<Session>().me!.id;
    final file = await ImagePicker().pickVideo(
      source: source,
      maxDuration: const Duration(minutes: 3),
    );
    if (file == null) return;
    if (await file.length() > _maxVideoBytes) {
      if (mounted) _say('video_too_large');
      return;
    }
    final bytes = await file.readAsBytes();
    _fs.sendMedia(
      widget.friendId,
      me: me,
      kind: 'video',
      bytes: bytes,
      filename: file.name.isEmpty ? 'video.mp4' : file.name,
      price: price,
    );
    _toBottom();
  }

  /// The mic: starts recording a voice note.
  Future<void> _startVoice() async {
    if (context.read<CallService>().busy) {
      _say('voice_in_call');
      return;
    }
    final rec = _recorder ??= AudioRecorder();
    try {
      if (!await rec.hasPermission()) {
        if (mounted) _say('voice_mic_denied');
        return;
      }
      // AAC (.m4a) plays everywhere; browsers that can't record it use Opus.
      final aac = await rec.isEncoderSupported(AudioEncoder.aacLc);
      _recName = aac ? 'voice.m4a' : 'voice.webm';
      final path = kIsWeb
          ? ''
          : '${(await getTemporaryDirectory()).path}/$_recName';
      await rec.start(
        RecordConfig(
          encoder: aac ? AudioEncoder.aacLc : AudioEncoder.opus,
          bitRate: 64000,
          numChannels: 1,
        ),
        path: path,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.read<I18n>().error(e))));
      }
      return;
    }
    if (!mounted) {
      await rec.cancel();
      return;
    }
    setState(() {
      _recording = true;
      _recStart = DateTime.now();
      _voicePrice = 0;
    });
    _recTick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      if (DateTime.now().difference(_recStart!) >= _maxVoice) {
        _stopVoice(send: true);
      } else {
        setState(() {});
      }
    });
  }

  /// Stops recording, and sends the voice note unless it was discarded.
  Future<void> _stopVoice({required bool send}) async {
    final rec = _recorder;
    if (!_recording || rec == null) return;
    _recTick?.cancel();
    final length = DateTime.now().difference(_recStart!);
    setState(() => _recording = false);
    if (!send) {
      await rec.cancel();
      return;
    }
    final path = await rec.stop();
    if (path == null || !mounted) return;
    if (length < const Duration(seconds: 1)) {
      _say('voice_too_short');
      return;
    }
    try {
      final bytes = await XFile(path).readAsBytes();
      if (!mounted) return;
      _fs.sendMedia(
        widget.friendId,
        me: context.read<Session>().me!.id,
        kind: 'voice',
        bytes: bytes,
        filename: _recName,
        durationMs: length.inMilliseconds,
        price: _voicePrice,
      );
      _toBottom();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.read<I18n>().error(e))));
      }
    }
  }

  Future<void> _pickGift() async {
    final i18n = context.read<I18n>();
    final wallet = context.read<WalletService>();
    final messenger = ScaffoldMessenger.of(context);
    final name = _fs.friend(widget.friendId)?.person.name ?? '';
    final pick = await showChatGiftSheet(context, friendName: name);
    if (pick == null || !mounted) return;
    final id = pick.id;
    if (pick.ask) {
      try {
        await _fs.requestGift(widget.friendId, id);
        _toBottom();
      } catch (e) {
        messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
      }
      return;
    }
    final g = wallet.gift(id);
    if (g != null && wallet.balance < g.price) {
      _noMoney();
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

  void _noMoney() {
    final i18n = context.read<I18n>();
    final nav = Navigator.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(i18n.t('gift_insufficient_balance')),
        action: SnackBarAction(
          label: i18n.t('add_money'),
          onPressed: () =>
              nav.push(MaterialPageRoute(builder: (_) => const WalletScreen())),
        ),
      ),
    );
  }

  /// Gift requests that are being answered (buttons show a spinner).
  final _answering = <int>{};

  /// Answers a gift request: send (I pay), decline, or cancel (mine).
  Future<void> _answer(ChatMsg m, String action) async {
    final i18n = context.read<I18n>();
    final wallet = context.read<WalletService>();
    final messenger = ScaffoldMessenger.of(context);
    if (action == 'send') {
      final price = (m.giftRequest!['price'] as num).toInt();
      final g = wallet.gift(m.giftRequest!['gift_id'] as String);
      if (wallet.balance < (g?.price ?? price)) {
        _noMoney();
        return;
      }
    }
    setState(() => _answering.add(m.id));
    try {
      await _fs.answerGiftRequest(widget.friendId, m, action);
      if (action == 'send') wallet.refresh().catchError((_) {});
    } catch (e) {
      if (e is ApiException && e.code == 'insufficient_balance') {
        _noMoney();
      } else {
        messenger.showSnackBar(SnackBar(content: Text(i18n.error(e))));
      }
    } finally {
      if (mounted) setState(() => _answering.remove(m.id));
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
    final wallet = context.watch<WalletService>();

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
                          else if (m.giftRequest != null)
                            _GiftRequestBubble(
                              m: m,
                              mine: mine,
                              name: f.person.name,
                              busy: _answering.contains(m.id),
                              onAnswer: (action) => _answer(m, action),
                            )
                          else
                            _Bubble(
                              m: m,
                              mine: mine,
                              seen: m.id == seenId,
                              seenLabel: i18n.t('chat_seen'),
                              onRetry: m.failed
                                  ? () => fs.retry(widget.friendId, m)
                                  : null,
                              onUnlock: m.locked ? () => _unlock(m) : null,
                              unlocking: _unlocking.contains(m.id),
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
                  if (_recording)
                    IconButton(
                      tooltip: i18n.t('voice_discard'),
                      onPressed: () => _stopVoice(send: false),
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        color: AppColors.muted,
                      ),
                    ),
                  Expanded(
                    child: _recording
                        ? _RecordingBar(
                            label: i18n.t('voice_recording'),
                            elapsed: DateTime.now().difference(_recStart!),
                            // Charge to listen, like a photo or video.
                            trailing:
                                wallet.mediaEnabled &&
                                    wallet.mediaPrices.isNotEmpty
                                ? PopupMenuButton<int>(
                                    tooltip: i18n.t('media_charge'),
                                    initialValue: _voicePrice,
                                    onSelected: (p) =>
                                        setState(() => _voicePrice = p),
                                    itemBuilder: (_) => [
                                      PopupMenuItem(
                                        value: 0,
                                        child: Text(i18n.t('media_free')),
                                      ),
                                      for (final p in wallet.mediaPrices)
                                        PopupMenuItem(
                                          value: p,
                                          child: Text('🔒 ${wallet.format(p)}'),
                                        ),
                                    ],
                                    child: _PriceChip(
                                      label: _voicePrice > 0
                                          ? '🔒 ${wallet.format(_voicePrice)}'
                                          : i18n.t('media_free'),
                                    ),
                                  )
                                : null,
                          )
                        : TextField(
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
                              contentPadding: const EdgeInsets.fromLTRB(
                                18,
                                12,
                                4,
                                12,
                              ),
                              // Attach and gift sit inside the box, so the
                              // text gets the row. Gift steps aside while
                              // typing, for even more room.
                              suffixIcon: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _InputIcon(
                                    tooltip: i18n.t('attach'),
                                    icon: Icons.attach_file_rounded,
                                    color: AppColors.violet,
                                    onTap: _attach,
                                  ),
                                  if (!_hasText)
                                    _InputIcon(
                                      tooltip: i18n.t('send_gift'),
                                      icon: Icons.card_giftcard_rounded,
                                      color: const Color(0xFFFF8A65),
                                      onTap: _pickGift,
                                    ),
                                  const SizedBox(width: 6),
                                ],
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
                    // Nothing typed: the mic records a voice note.
                    child: _recording || _hasText
                        ? IconButton(
                            tooltip: i18n.t('chat_hint'),
                            onPressed: _recording
                                ? () => _stopVoice(send: true)
                                : _send,
                            icon: const Icon(
                              Icons.send_rounded,
                              color: Colors.white,
                            ),
                          )
                        : IconButton(
                            tooltip: i18n.t('voice_record'),
                            onPressed: _startVoice,
                            icon: const Icon(
                              Icons.mic_rounded,
                              color: Colors.white,
                            ),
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

/// A gift request in the chat: what was asked for, its state, and for the
/// asked person Send and Decline (the asker can Cancel while it waits).
class _GiftRequestBubble extends StatelessWidget {
  const _GiftRequestBubble({
    required this.m,
    required this.mine,
    required this.name,
    required this.busy,
    required this.onAnswer,
  });
  final ChatMsg m;
  final bool mine, busy;
  final String name;
  final ValueChanged<String> onAnswer;

  @override
  Widget build(BuildContext context) {
    final i18n = context.watch<I18n>();
    final wallet = context.watch<WalletService>();
    final r = m.giftRequest!;
    final status = r['status'] as String? ?? 'pending';
    final price = (r['price'] as num?)?.toInt() ?? 0;
    final giftName = '${i18n.t('gift_${r['gift_id']}')} ${r['emoji']}';
    final title = mine
        ? i18n.t('gift_request_mine', {'gift': giftName})
        : i18n.t('gift_request_theirs', {'name': name, 'gift': giftName});
    final pending = status == 'pending';
    final sub = switch (status) {
      'sent' when mine => i18n.t('gift_request_sent_mine', {
        'name': name,
        'amount': wallet.format((r['net'] as num?)?.toInt() ?? 0),
      }),
      'sent' => i18n.t('gift_request_sent_theirs'),
      'declined' when mine => i18n.t('gift_request_declined_mine', {
        'name': name,
      }),
      'declined' => i18n.t('gift_request_declined_theirs'),
      'cancelled' => i18n.t('gift_request_cancelled'),
      _ when mine => i18n.t('gift_request_waiting', {'name': name}),
      _ => wallet.format(price),
    };
    final time =
        '${m.createdAt.hour.toString().padLeft(2, '0')}:${m.createdAt.minute.toString().padLeft(2, '0')}';
    final closed = status == 'declined' || status == 'cancelled';
    // The theme's outlined buttons are full width; in a row that can't lay out.
    final small = OutlinedButton.styleFrom(
      minimumSize: const Size(0, 40),
      padding: const EdgeInsets.symmetric(horizontal: 12),
    );
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Opacity(
        opacity: closed ? 0.6 : 1,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 270),
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: const Color(0xFFFFC94D), width: 1.5),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFFFB04D).withValues(alpha: 0.18),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.volunteer_activism_rounded,
                    size: 18,
                    color: Color(0xFFB25A1E),
                  ),
                  const SizedBox(width: 6),
                  Text('${r['emoji']}', style: const TextStyle(fontSize: 40)),
                ],
              ),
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
                style: TextStyle(
                  color: status == 'sent'
                      ? const Color(0xFF1E9E6A)
                      : const Color(0xFFB25A1E),
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
              if (pending) ...[
                const SizedBox(height: 10),
                if (busy)
                  const SizedBox(
                    height: 36,
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                else if (mine)
                  OutlinedButton(
                    style: small,
                    onPressed: () => onAnswer('cancel'),
                    child: Text(i18n.t('gift_request_cancel')),
                  )
                else
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          style: small,
                          onPressed: () => onAnswer('decline'),
                          child: Text(i18n.t('gift_request_decline')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.rose,
                            minimumSize: const Size(0, 40),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          onPressed: () => onAnswer('send'),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              i18n.t('gift_request_send', {
                                'price': wallet.format(price),
                              }),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
              const SizedBox(height: 4),
              Text(
                time,
                style: const TextStyle(color: AppColors.muted, fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small icon button inside the message box.
class _InputIcon extends StatelessWidget {
  const _InputIcon({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onTap,
  });
  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onTap,
    icon: Icon(icon, color: color, size: 22),
    visualDensity: VisualDensity.compact,
    constraints: const BoxConstraints(minWidth: 38, minHeight: 40),
    padding: EdgeInsets.zero,
  );
}

/// In place of the text box while a voice note records: a red dot and time.
class _RecordingBar extends StatelessWidget {
  const _RecordingBar({
    required this.label,
    required this.elapsed,
    this.trailing,
  });
  final String label;
  final Duration elapsed;

  /// The price picker, when paid media is on.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Container(
    height: 48,
    padding: const EdgeInsets.symmetric(horizontal: 18),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(26),
    ),
    child: Row(
      children: [
        // Blinks once a second.
        Opacity(
          opacity: elapsed.inMilliseconds % 1000 < 500 ? 1 : 0.3,
          child: const Icon(
            Icons.fiber_manual_record_rounded,
            color: Color(0xFFE53950),
            size: 14,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          formatDuration(elapsed),
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppColors.muted),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// "Free" or "🔒 ₹20": what the voice note being recorded will cost.
class _PriceChip extends StatelessWidget {
  const _PriceChip({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: AppColors.violet.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Text(
      label,
      style: const TextStyle(
        color: AppColors.violet,
        fontWeight: FontWeight.w700,
        fontSize: 12,
      ),
    ),
  );
}

/// "Charge to view": Free or one of the allowed prices, for the next photo
/// or video.
class _PricePicker extends StatelessWidget {
  const _PricePicker({
    required this.title,
    required this.freeLabel,
    required this.prices,
    required this.format,
    required this.value,
    required this.onChanged,
    this.hint,
  });
  final String title, freeLabel;
  final String? hint;
  final List<int> prices;
  final String Function(int) format;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.titleSmall
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final p in [0, ...prices])
              ChoiceChip(
                label: Text(p == 0 ? freeLabel : '🔒 ${format(p)}'),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                selected: value == p,
                onSelected: (_) => onChanged(p),
              ),
          ],
        ),
        if (hint != null) ...[
          const SizedBox(height: 6),
          Text(
            hint!,
            style: const TextStyle(color: AppColors.muted, fontSize: 12),
          ),
        ],
        const Divider(height: 24),
      ],
    ),
  );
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
    this.onUnlock,
    this.unlocking = false,
  });
  final ChatMsg m;
  final bool mine, seen;
  final String seenLabel;
  final VoidCallback? onRetry;

  /// Paid media I haven't opened: pays for it.
  final VoidCallback? onUnlock;
  final bool unlocking;

  @override
  Widget build(BuildContext context) {
    final time =
        '${m.createdAt.hour.toString().padLeft(2, '0')}:${m.createdAt.minute.toString().padLeft(2, '0')}';
    final kind = m.mediaKind;
    final wallet = context.read<WalletService>();
    final i18n = context.read<I18n>();
    // Photos and videos (and anything locked) fill the bubble, with a frame.
    final framed = kind == 'image' || kind == 'video' || m.locked;
    final Widget content = m.locked
        ? ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: LockedMedia(
              m: m,
              label: i18n.t('media_unlock', {'amount': wallet.format(m.price)}),
              onUnlock: onUnlock ?? () {},
              busy: unlocking,
            ),
          )
        : switch (kind) {
            'image' || 'video' => ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  kind == 'image' ? ChatImage(m: m) : ChatVideo(m: m),
                  // Still uploading.
                  if (m.pending)
                    const SizedBox(
                      width: 36,
                      height: 36,
                      child: CircularProgressIndicator(
                        strokeWidth: 3,
                        color: Colors.white,
                      ),
                    ),
                ],
              ),
            ),
            'voice' => ChatVoice(m: m, mine: mine),
            _ => LinkText(
              m.body,
              style: TextStyle(
                color: mine ? Colors.white : AppColors.ink,
                fontSize: 15,
              ),
              linkColor: mine ? Colors.white : AppColors.violet,
            ),
          };
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onTap: onRetry,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.75,
          ),
          margin: const EdgeInsets.symmetric(vertical: 3),
          padding: framed
              ? const EdgeInsets.fromLTRB(4, 4, 10, 6)
              : const EdgeInsets.fromLTRB(14, 9, 14, 7),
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
              content,
              SizedBox(height: framed ? 4 : 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Paid media: its price, and (mine) whether they opened it.
                  if (m.price > 0 && !m.locked) ...[
                    Icon(
                      mine && !m.unlocked
                          ? Icons.lock_rounded
                          : Icons.lock_open_rounded,
                      size: 12,
                      color: mine ? Colors.white70 : AppColors.muted,
                    ),
                    const SizedBox(width: 3),
                    Flexible(
                      child: Text(
                        mine
                            ? '${wallet.format(m.price)} · ${i18n.t(m.unlocked ? 'media_opened' : 'media_not_opened')}'
                            : wallet.format(m.price),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: mine ? Colors.white70 : AppColors.muted,
                          fontSize: 11,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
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
