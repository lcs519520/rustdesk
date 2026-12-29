import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:zxing2/qrcode.dart';

import '../../common.dart' hide Dialog;
import '../formatter/id_formatter.dart';

class WanFengQrTarget {
  final String id;
  final String password;
  const WanFengQrTarget({required this.id, required this.password});
}

class WanFengCommandResult {
  final String peerId;
  final String reqId;
  final String action;
  final bool ok;
  final String msg;

  const WanFengCommandResult({
    required this.peerId,
    required this.reqId,
    required this.action,
    required this.ok,
    required this.msg,
  });
}

class WanFengCommandBus {
  static final StreamController<WanFengCommandResult> _controller =
      StreamController<WanFengCommandResult>.broadcast();

  static Stream<WanFengCommandResult> get stream => _controller.stream;

  static void dispatch(String peerId, String rawJson) {
    try {
      final map = jsonDecode(rawJson) as Map<String, dynamic>;
      _controller.add(WanFengCommandResult(
        peerId: peerId,
        reqId: (map['id'] ?? '').toString(),
        action: (map['action'] ?? '').toString(),
        ok: map['ok'] == true,
        msg: (map['msg'] ?? '').toString(),
      ));
    } catch (_) {}
  }

  static Future<WanFengCommandResult?> waitFor(
    String reqId, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    try {
      return await stream
          .firstWhere((e) => e.reqId == reqId)
          .timeout(timeout);
    } catch (_) {
      return null;
    }
  }
}

String buildWanFengQrPayload(String id, String password) {
  final cleanId = id.replaceAll(RegExp(r'\s+'), '');
  if (password.isEmpty) {
    return 'wanfeng://connect?id=$cleanId';
  }
  final encodedPwd = base64Url.encode(utf8.encode(password));
  return 'wanfeng://connect?id=$cleanId&p=$encodedPwd';
}

WanFengQrTarget? parseWanFengQrPayload(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  try {
    final uri = Uri.tryParse(text);
    if (uri != null &&
        (uri.scheme == 'wanfeng' || uri.scheme == 'rustdesk')) {
      final id = (uri.queryParameters['id'] ?? uri.host)
          .replaceAll(RegExp(r'\s+'), '');
      if (id.isEmpty) return null;
      var pwd = '';
      final encP = uri.queryParameters['p'];
      if (encP != null && encP.isNotEmpty) {
        try {
          pwd = utf8.decode(base64Url.decode(base64Url.normalize(encP)));
        } catch (_) {
          pwd = encP;
        }
      } else if (uri.queryParameters['pwd'] != null) {
        pwd = uri.queryParameters['pwd']!;
      }
      return WanFengQrTarget(id: id, password: pwd);
    }
  } catch (_) {}
  return null;
}

Future<void> showWanFengQrDialog(
  BuildContext context, {
  required String id,
  required String password,
  String title = '扫码一键连接',
}) async {
  final cleanId = id.replaceAll(RegExp(r'\s+'), '');
  if (cleanId.isEmpty) {
    showToast('本机 ID 尚未就绪，请稍后再试');
    return;
  }
  final payload = buildWanFengQrPayload(cleanId, password);
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final cardBg = isDark ? const Color(0xFF1A2436) : Colors.white;
  final primaryText =
      isDark ? const Color(0xFFF1F5F9) : const Color(0xFF1E293B);
  final secondaryText =
      isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
  final accent = isDark ? const Color(0xFF60A5FA) : const Color(0xFF2575D6);

  await showDialog(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: cardBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.qr_code_2_rounded, color: accent, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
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
                    onPressed: () => Navigator.of(ctx).pop(),
                    splashRadius: 18,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: QrImageView(
                  data: payload,
                  version: QrVersions.auto,
                  size: 188,
                  backgroundColor: Colors.white,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'ID：${formatID(cleanId)}',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: primaryText,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '使用晚风远程助手手机端或桌面端扫码/识图即可直连',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11.5, color: secondaryText),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: payload));
                        showToast('已复制快捷连接口令');
                      },
                      icon: const Icon(Icons.link_rounded, size: 16),
                      label: const Text('复制口令'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: accent,
                        side: BorderSide(color: accent.withOpacity(0.5)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      child: const Text('完成'),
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
}

Future<void> showWanFengDesktopScanDialog(
  BuildContext context,
  void Function(String id, String password) onConnect,
) async {
  final textCtrl = TextEditingController();
  String? errMsg;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final cardBg = isDark ? const Color(0xFF1A2436) : Colors.white;
  final primaryText =
      isDark ? const Color(0xFFF1F5F9) : const Color(0xFF1E293B);
  final secondaryText =
      isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
  final accent = isDark ? const Color(0xFF60A5FA) : const Color(0xFF2575D6);

  await showDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        Future<void> pickAndDecodeQr() async {
          try {
            final picked = await FilePicker.platform.pickFiles(
              type: FileType.image,
              allowMultiple: false,
            );
            if (picked == null || picked.files.isEmpty) return;
            final path = picked.files.first.path;
            if (path == null) return;
            final bytes = await File(path).readAsBytes();
            final decodedImg = img.decodeImage(bytes);
            if (decodedImg == null) {
              setState(() => errMsg = '无法读取该图片');
              return;
            }
            final source = RGBLuminanceSource(
              decodedImg.width,
              decodedImg.height,
              decodedImg
                  .getBytes(order: img.ChannelOrder.abgr)
                  .buffer
                  .asInt32List(),
            );
            final bitmap = BinaryBitmap(HybridBinarizer(source));
            final result = QRCodeReader().decode(bitmap);
            final parsed = parseWanFengQrPayload(result.text);
            if (parsed == null) {
              setState(() => errMsg = '二维码不是有效的晚风连接码');
              return;
            }
            Navigator.of(ctx).pop();
            onConnect(parsed.id, parsed.password);
          } catch (_) {
            setState(() => errMsg = '未在图片中识别到有效二维码');
          }
        }

        void submitText() {
          final parsed = parseWanFengQrPayload(textCtrl.text);
          if (parsed == null) {
            setState(() => errMsg = '请粘贴以 wanfeng:// 开头的连接口令');
            return;
          }
          Navigator.of(ctx).pop();
          onConnect(parsed.id, parsed.password);
        }

        return Dialog(
          backgroundColor: cardBg,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.qr_code_scanner_rounded,
                          color: accent, size: 22),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '扫码 / 识图快捷连接',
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
                        onPressed: () => Navigator.of(ctx).pop(),
                        splashRadius: 18,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: pickAndDecodeQr,
                      icon: const Icon(Icons.image_search_rounded, size: 18),
                      label: const Text('选择二维码截图识别并连接'),
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '或粘贴快捷口令（wanfeng://connect?...）：',
                    style: TextStyle(fontSize: 12, color: secondaryText),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: textCtrl,
                    decoration: InputDecoration(
                      hintText: 'wanfeng://connect?id=...&p=...',
                      isDense: true,
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                    onSubmitted: (_) => submitText(),
                  ),
                  if (errMsg != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      errMsg!,
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFFEF4444)),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: submitText,
                        style: FilledButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: Colors.white,
                        ),
                        child: const Text('口令连接'),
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
  textCtrl.dispose();
}
