import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher_string.dart';

import '../../common.dart' hide Dialog;
import '../../models/platform_model.dart';
import '../formatter/id_formatter.dart';

const String kWanFengDefaultHost = '183.233.155.146';
const String kWanFengDefaultKey =
    'Aj5ta7D9feeYGSF58eb+B5tkum3tmPX+q0kAdVYSTYI=';

String resolveWanFengHubBaseUrl() {
  var host = '';
  try {
    host = bind.mainGetOptionSync(key: 'custom-rendezvous-server').trim();
  } catch (_) {}
  if (host.isEmpty) {
    host = kWanFengDefaultHost;
  }
  host = host.replaceFirst(RegExp(r'^https?://'), '');
  if (host.contains('/')) {
    host = host.split('/').first;
  }
  if (host.contains(':') && !host.startsWith('[')) {
    host = host.split(':').first;
  }
  return 'http://$host:21118';
}

String resolveWanFengHubKey() {
  var key = '';
  try {
    key = bind.mainGetOptionSync(key: 'key').trim();
  } catch (_) {}
  return key.isEmpty ? kWanFengDefaultKey : key;
}

Future<void> openWanFengWebConsole() async {
  final url = '${resolveWanFengHubBaseUrl()}/';
  try {
    final launched =
        await launchUrlString(url, mode: LaunchMode.externalApplication);
    if (!launched) {
      showToast('请手动在浏览器打开：$url');
    }
  } catch (_) {
    showToast('请手动在浏览器打开：$url');
  }
}

class WanFengInviteItem {
  final String inviteId;
  final String fromId;
  final String fromName;
  final String password;
  final String toId;
  final String note;
  final int expiresIn;

  const WanFengInviteItem({
    required this.inviteId,
    required this.fromId,
    required this.fromName,
    required this.password,
    required this.toId,
    required this.note,
    required this.expiresIn,
  });

  factory WanFengInviteItem.fromJson(Map<String, dynamic> j) {
    return WanFengInviteItem(
      inviteId: (j['invite_id'] ?? '').toString(),
      fromId: (j['from_id'] ?? '').toString(),
      fromName: (j['from_name'] ?? '').toString(),
      password: (j['password'] ?? '').toString(),
      toId: (j['to_id'] ?? '').toString(),
      note: (j['note'] ?? '').toString(),
      expiresIn: (j['expires_in'] is int) ? j['expires_in'] as int : 120,
    );
  }
}

Future<void> showWanFengInviteDialog(
  BuildContext context, {
  required String myId,
  required String password,
}) async {
  final cleanId = myId.replaceAll(RegExp(r'\s+'), '');
  if (cleanId.isEmpty) {
    showToast('本机 ID 尚未就绪，请稍后再试');
    return;
  }

  final toCtrl = TextEditingController();
  final noteCtrl = TextEditingController();
  bool includePwd = true;
  bool sending = false;
  String? activeInviteId;
  String statusText = '';
  bool isDone = false;
  bool isAccepted = false;
  int remaining = 120;
  Timer? pollTimer;

  final isDark = Theme.of(context).brightness == Brightness.dark;
  final cardBg = isDark ? const Color(0xFF1A2436) : Colors.white;
  final primaryText =
      isDark ? const Color(0xFFF1F5F9) : const Color(0xFF1E293B);
  final secondaryText =
      isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
  final accent = isDark ? const Color(0xFF60A5FA) : const Color(0xFF2575D6);

  Future<void> cancelActiveInvite() async {
    pollTimer?.cancel();
    pollTimer = null;
    if (activeInviteId == null || isDone) return;
    final idToCancel = activeInviteId!;
    activeInviteId = null;
    try {
      await http
          .post(
            Uri.parse('${resolveWanFengHubBaseUrl()}/api/wf/invite/ack'),
            headers: {
              'Content-Type': 'application/json',
              'X-WF-Key': resolveWanFengHubKey(),
            },
            body: jsonEncode({
              'invite_id': idToCancel,
              'status': 'cancelled',
              'by_id': cleanId,
            }),
          )
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  await showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        Future<void> sendInvite() async {
          if (sending) return;
          setState(() {
            sending = true;
            statusText = '正在发送协助邀请...';
            isDone = false;
            isAccepted = false;
          });
          try {
            final hostName = Platform.localHostname;
            final resp = await http
                .post(
                  Uri.parse('${resolveWanFengHubBaseUrl()}/api/wf/invite'),
                  headers: {
                    'Content-Type': 'application/json',
                    'X-WF-Key': resolveWanFengHubKey(),
                  },
                  body: jsonEncode({
                    'from_id': cleanId,
                    'from_name': hostName,
                    'password': includePwd ? password : '',
                    'to_id': toCtrl.text.replaceAll(RegExp(r'\s+'), ''),
                    'note': noteCtrl.text.trim(),
                  }),
                )
                .timeout(const Duration(seconds: 5));
            if (resp.statusCode != 200) {
              setState(() {
                sending = false;
                statusText = '发送失败（服务端返回 ${resp.statusCode}，请确认群晖已更新新版服务端）';
              });
              return;
            }
            final data = jsonDecode(resp.body) as Map<String, dynamic>;
            if (data['ok'] != true) {
              setState(() {
                sending = false;
                statusText = '发送失败：${data['error'] ?? '未知错误'}';
              });
              return;
            }
            activeInviteId = (data['invite_id'] ?? '').toString();
            remaining = (data['expires_in'] is int)
                ? data['expires_in'] as int
                : 120;
            setState(() {
              sending = false;
              statusText = '已发出邀请，等待主控端接管（剩余 ${remaining}s）...';
            });

            pollTimer?.cancel();
            pollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
              if (activeInviteId == null) return;
              try {
                final sResp = await http
                    .get(
                      Uri.parse(
                          '${resolveWanFengHubBaseUrl()}/api/wf/invite/status?invite_id=${Uri.encodeQueryComponent(activeInviteId!)}'),
                      headers: {'X-WF-Key': resolveWanFengHubKey()},
                    )
                    .timeout(const Duration(seconds: 4));
                if (sResp.statusCode != 200) return;
                final sData = jsonDecode(sResp.body) as Map<String, dynamic>;
                final st = (sData['status'] ?? 'pending').toString();
                final rem = (sData['expires_in'] is int)
                    ? sData['expires_in'] as int
                    : 0;
                if (!ctx.mounted) return;
                if (st == 'accepted') {
                  pollTimer?.cancel();
                  setState(() {
                    isDone = true;
                    isAccepted = true;
                    statusText = '✅ 主控端已接受邀请，正在为您远程接入...';
                  });
                } else if (st == 'rejected') {
                  pollTimer?.cancel();
                  setState(() {
                    isDone = true;
                    statusText = '对方当前暂不方便，请稍后再试';
                  });
                } else if (st == 'expired' || rem <= 0) {
                  pollTimer?.cancel();
                  setState(() {
                    isDone = true;
                    statusText = '邀请已超时，可点击下方按钮重新发送';
                  });
                } else {
                  setState(() {
                    remaining = rem;
                    statusText = '已发出邀请，等待主控端接管（剩余 ${remaining}s）...';
                  });
                }
              } catch (_) {}
            });
          } catch (e) {
            if (ctx.mounted) {
              setState(() {
                sending = false;
                statusText = '无法连接邀请中心，请确认群晖已升级至新版晚风服务端';
              });
            }
          }
        }

        return Dialog(
          backgroundColor: cardBg,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.support_agent_rounded,
                          color: accent, size: 22),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '邀请远程协助',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: primaryText,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.close_rounded,
                            size: 18, color: secondaryText),
                        onPressed: () async {
                          await cancelActiveInvite();
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        },
                        splashRadius: 18,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '本机 ID：${formatID(cleanId)}',
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: secondaryText),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: toCtrl,
                    enabled: activeInviteId == null || isDone,
                    decoration: InputDecoration(
                      labelText: '目标主控端 ID（留空则通知所有在线主控端）',
                      hintText: '可选填，如 117 440 522',
                      isDense: true,
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    enabled: activeInviteId == null || isDone,
                    maxLength: 80,
                    decoration: InputDecoration(
                      labelText: '协助说明（选填）',
                      hintText: '例如：帮我看下表格/软件报错',
                      counterText: '',
                      isDense: true,
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      SizedBox(
                        width: 24,
                        height: 24,
                        child: Checkbox(
                          value: includePwd,
                          onChanged: (activeInviteId == null || isDone)
                              ? (v) => setState(() => includePwd = v ?? true)
                              : null,
                          activeColor: accent,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '附带当前密码（主控端点击即免输密码接管）',
                          style: TextStyle(fontSize: 12, color: secondaryText),
                        ),
                      ),
                    ],
                  ),
                  if (statusText.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: isAccepted
                            ? const Color(0xFF10B981).withOpacity(0.14)
                            : accent.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        statusText,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: isAccepted
                              ? const Color(0xFF059669)
                              : primaryText,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () async {
                          await cancelActiveInvite();
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        },
                        child: Text(
                            activeInviteId != null && !isDone ? '取消邀请' : '关闭'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed:
                            (sending || (activeInviteId != null && !isDone))
                                ? null
                                : () {
                                    activeInviteId = null;
                                    sendInvite();
                                  },
                        icon: const Icon(Icons.send_rounded, size: 15),
                        label: Text(isDone ? '重新邀请' : '发送邀请'),
                        style: FilledButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
  pollTimer?.cancel();
  toCtrl.dispose();
  noteCtrl.dispose();
}

class WanFengInviteWatcher {
  Timer? _timer;
  final Set<String> _handledIds = {};
  bool _dialogShowing = false;
  bool _polling = false;

  void start(BuildContext Function() getContext, String Function() getMyId) {
    if (_timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (_polling || _dialogShowing) return;
      _polling = true;
      try {
        final myId = getMyId().replaceAll(RegExp(r'\s+'), '');
        final uri = Uri.parse(
            '${resolveWanFengHubBaseUrl()}/api/wf/invites?to_id=${Uri.encodeQueryComponent(myId)}');
        final resp = await http
            .get(uri, headers: {'X-WF-Key': resolveWanFengHubKey()})
            .timeout(const Duration(seconds: 3));
        if (resp.statusCode != 200) return;
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final rawList = data['invites'];
        if (rawList is! List || rawList.isEmpty) return;
        for (final item in rawList) {
          if (item is! Map<String, dynamic>) continue;
          final inv = WanFengInviteItem.fromJson(item);
          if (inv.inviteId.isEmpty || _handledIds.contains(inv.inviteId)) {
            continue;
          }
          _handledIds.add(inv.inviteId);
          final ctx = getContext();
          if (!ctx.mounted) return;
          _dialogShowing = true;
          await _showIncomingInviteDialog(ctx, inv, myId);
          _dialogShowing = false;
          break;
        }
      } catch (_) {
        // Silent when server hasn't upgraded yet or offline
      } finally {
        _polling = false;
      }
    });
  }

  Future<void> _ack(String inviteId, String status, String myId) async {
    try {
      await http
          .post(
            Uri.parse('${resolveWanFengHubBaseUrl()}/api/wf/invite/ack'),
            headers: {
              'Content-Type': 'application/json',
              'X-WF-Key': resolveWanFengHubKey(),
            },
            body: jsonEncode({
              'invite_id': inviteId,
              'status': status,
              'by_id': myId,
            }),
          )
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  Future<void> _showIncomingInviteDialog(
    BuildContext context,
    WanFengInviteItem inv,
    String myId,
  ) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF1A2436) : Colors.white;
    final primaryText =
        isDark ? const Color(0xFFF1F5F9) : const Color(0xFF1E293B);
    final secondaryText =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final accent = isDark ? const Color(0xFF60A5FA) : const Color(0xFF2575D6);

    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        backgroundColor: cardBg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: accent.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(Icons.notifications_active_rounded,
                          color: accent, size: 20),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '收到远程协助邀请',
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: primaryText,
                            ),
                          ),
                          Text(
                            '有效期剩余约 ${inv.expiresIn} 秒',
                            style: TextStyle(
                                fontSize: 11.5, color: secondaryText),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: accent.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: accent.withOpacity(0.25)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        inv.fromName.isEmpty ? '被控电脑' : inv.fromName,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: primaryText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '设备 ID：${formatID(inv.fromId)}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: accent,
                        ),
                      ),
                      if (inv.note.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          '说明：${inv.note}',
                          style: TextStyle(fontSize: 12, color: secondaryText),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton(
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: const Text('暂缓处理'),
                    ),
                    const SizedBox(width: 10),
                    FilledButton.icon(
                      onPressed: () => Navigator.of(ctx).pop(true),
                      icon: const Icon(Icons.desktop_windows_rounded, size: 16),
                      label: const Text('立即接管'),
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (accepted == true) {
      await _ack(inv.inviteId, 'accepted', myId);
      if (context.mounted) {
        connect(
          context,
          inv.fromId,
          password: inv.password.isEmpty ? null : inv.password,
        );
      }
    } else {
      await _ack(inv.inviteId, 'rejected', myId);
    }
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}
