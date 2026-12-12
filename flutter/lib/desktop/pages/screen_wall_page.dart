import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/widgets/liquid_glass.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

enum _WallLayout { one, two, three, four, adaptive }

class ScreenWallPage extends StatefulWidget {
  const ScreenWallPage({Key? key}) : super(key: key);

  @override
  State<ScreenWallPage> createState() => _ScreenWallPageState();
}

class _ScreenWallPageState extends State<ScreenWallPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  static const Size _lockedMainSize = Size(940, 640);
  _WallLayout _layout = _WallLayout.adaptive;
  final List<Peer> _wallPeers = [];
  final Map<String, GlobalKey<_WallScreenTileState>> _tileKeys = {};
  bool _isFullscreen = false;
  bool _togglingFullscreen = false;
  Offset? _preFullscreenPosition;

  List<Peer> _availablePeers() {
    final peers = <String, Peer>{};
    for (final peer in gFFI.recentPeersModel.peers) {
      peers[peer.id] = peer;
    }
    for (final peer in gFFI.favoritePeersModel.peers) {
      peers[peer.id] = peer;
    }
    for (final peer in gFFI.lanPeersModel.peers) {
      peers[peer.id] = peer;
    }
    return peers.values.toList();
  }

  Future<void> _showAddDialog() async {
    final peers = _availablePeers();
    final selected = _wallPeers.map((peer) => peer.id).toSet();
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (context) => _PeerPickerDialog(peers: peers, selected: selected),
    );
    if (result == null) return;

    // Disconnect removed tiles before updating state
    final removedIds =
        _wallPeers.where((p) => !result.contains(p.id)).map((p) => p.id).toList();
    for (final id in removedIds) {
      await _tileKeys[id]?.currentState?.disconnect();
      _tileKeys.remove(id);
    }

    setState(() {
      _wallPeers
        ..clear()
        ..addAll(peers.where((peer) => result.contains(peer.id)));
      for (final peer in _wallPeers) {
        _tileKeys.putIfAbsent(peer.id, () => GlobalKey<_WallScreenTileState>());
      }
    });
  }

  Future<void> _connectAll() async {
    if (_wallPeers.isEmpty) {
      showToast('请先添加设备到屏幕墙');
      return;
    }
    for (final peer in _wallPeers) {
      _tileKeys[peer.id]?.currentState?.connect();
    }
  }

  Future<void> _disconnectAll() async {
    for (final peer in _wallPeers) {
      await _tileKeys[peer.id]?.currentState?.disconnect();
    }
    showToast('已断开全部屏幕墙画面');
  }

  Future<void> _clearAll() async {
    await _disconnectAll();
    if (!mounted) return;
    setState(() {
      _wallPeers.clear();
      _tileKeys.clear();
    });
  }

  Future<void> _removePeer(Peer peer) async {
    await _tileKeys[peer.id]?.currentState?.disconnect();
    if (!mounted) return;
    setState(() {
      _wallPeers.removeWhere((item) => item.id == peer.id);
      _tileKeys.remove(peer.id);
    });
  }

  Future<void> _restoreLockedMainWindow() async {
    try {
      if (await windowManager.isFullScreen()) {
        await windowManager.setFullScreen(false);
      }
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      }
      if (isWin10) {
        await windowManager.setAsFrameless();
      }
      await windowManager.setMinimumSize(_lockedMainSize);
      await windowManager.setMaximumSize(_lockedMainSize);
      await windowManager.setSize(_lockedMainSize);
      await windowManager.setMaximizable(false);
      await windowManager.setResizable(false);
      if (_preFullscreenPosition != null) {
        await windowManager.setPosition(_preFullscreenPosition!);
      } else {
        await windowManager.center();
      }
    } catch (_) {}
  }

  Future<void> _toggleFullscreen() async {
    if (_togglingFullscreen) return;
    _togglingFullscreen = true;
    try {
      final next = !_isFullscreen;
      if (next) {
        try {
          _preFullscreenPosition = await windowManager.getPosition();
        } catch (_) {}
        // Temporarily release the 940x640 fixed-size lock so OS fullscreen fits the monitor.
        await windowManager.setMaximumSize(const Size(16384, 16384));
        await windowManager.setResizable(true);
        await windowManager.setMaximizable(true);
        await windowManager.setFullScreen(true);
      } else {
        await _restoreLockedMainWindow();
      }
      if (mounted) {
        setState(() => _isFullscreen = next);
      }
    } finally {
      _togglingFullscreen = false;
    }
  }

  @override
  void dispose() {
    if (_isFullscreen) {
      _isFullscreen = false;
      _restoreLockedMainWindow();
    }
    super.dispose();
  }

  int _columnsFor(double width) {
    switch (_layout) {
      case _WallLayout.one:
        return 1;
      case _WallLayout.two:
        return 2;
      case _WallLayout.three:
        return 3;
      case _WallLayout.four:
        return 4;
      case _WallLayout.adaptive:
        if (_wallPeers.length <= 1) return 1;
        if (width >= 1300) return 4;
        if (width >= 920) return 3;
        if (width >= 560) return 2;
        return 1;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardColor = isDark ? const Color(0xBA1D293E) : Colors.white;
    final borderColor =
        isDark ? const Color(0x3894B8E8) : const Color(0xD8D7E4F4);
    final accentColor =
        isDark ? const Color(0xFF60A5FA) : const Color(0xFF2575D6);
    final primaryText =
        isDark ? const Color(0xFFF1F5F9) : const Color(0xFF1E293B);
    final secondaryText =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: LiquidGlassBackdrop(
        child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header
            Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0x3D3B82F6)
                        : const Color(0xF5EFF7FF),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.dashboard_customize_rounded,
                    size: 19,
                    color: accentColor,
                  ),
                ),
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '多机屏幕墙 · ${_wallPeers.length} 台',
                      style: TextStyle(
                        color: primaryText,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '双击任意画面可打开独立控制窗口',
                      style: TextStyle(
                        color: secondaryText,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                Tooltip(
                  message: '从最近/收藏/局域网列表选择设备加入屏幕墙',
                  child: FilledButton.icon(
                    onPressed: _showAddDialog,
                    icon: const Icon(Icons.add_rounded, size: 17),
                    label: const Text('添加设备'),
                    style: FilledButton.styleFrom(
                      backgroundColor: accentColor,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Tooltip(
                  message: '清空当前屏幕墙中的所有设备',
                  child: OutlinedButton.icon(
                    onPressed: _wallPeers.isEmpty ? null : _clearAll,
                    icon: const Icon(Icons.delete_outline_rounded, size: 16),
                    label: const Text('清空列表'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: secondaryText,
                      side: BorderSide(color: borderColor),
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Clean Labeled Toolbar
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: cardColor,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: borderColor),
              ),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '网格布局：',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: secondaryText,
                    ),
                  ),
                  _layoutButton(_WallLayout.one, '1×1', '单屏放大显示', isDark,
                      accentColor, borderColor, secondaryText),
                  _layoutButton(_WallLayout.two, '2×2', '每行显示 2 台设备', isDark,
                      accentColor, borderColor, secondaryText),
                  _layoutButton(_WallLayout.three, '3×3', '每行显示 3 台设备', isDark,
                      accentColor, borderColor, secondaryText),
                  _layoutButton(_WallLayout.four, '4×4', '每行显示 4 台设备', isDark,
                      accentColor, borderColor, secondaryText),
                  _layoutButton(_WallLayout.adaptive, '自适应', '按窗口宽度自动分栏',
                      isDark, accentColor, borderColor, secondaryText),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: '同时连接屏幕墙中所有设备的实时画面',
                    child: FilledButton.icon(
                      onPressed: _connectAll,
                      icon: const Icon(Icons.play_arrow_rounded, size: 17),
                      label: const Text('并发连接'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        backgroundColor: accentColor,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 13),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                  ),
                  Tooltip(
                    message: '断开屏幕墙中所有正在播放的远程画面',
                    child: FilledButton.icon(
                      onPressed: _disconnectAll,
                      icon: const Icon(Icons.stop_rounded, size: 17),
                      label: const Text('全部断开'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        backgroundColor: const Color(0xFFD94A5B),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 13),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                  ),
                  Tooltip(
                    message: _isFullscreen ? '退出全屏模式' : '切换窗口全屏监控',
                    child: OutlinedButton.icon(
                      onPressed: _toggleFullscreen,
                      icon: Icon(
                        _isFullscreen
                            ? Icons.fullscreen_exit_rounded
                            : Icons.fullscreen_rounded,
                        size: 17,
                      ),
                      label: Text(_isFullscreen ? '退出全屏' : '全屏监控'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 34),
                        foregroundColor: primaryText,
                        side: BorderSide(color: borderColor),
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Live Video Grid
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (_wallPeers.isEmpty) {
                    return _buildEmptyState(accentColor, primaryText, secondaryText);
                  }
                  final columns = _columnsFor(constraints.maxWidth);
                  return GridView.builder(
                    padding: EdgeInsets.zero,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      crossAxisSpacing: 14,
                      mainAxisSpacing: 14,
                      childAspectRatio: columns == 1 ? 1.7 : 1.45,
                    ),
                    itemCount: _wallPeers.length,
                    itemBuilder: (context, index) {
                      final peer = _wallPeers[index];
                      final tileKey = _tileKeys.putIfAbsent(
                        peer.id,
                        () => GlobalKey<_WallScreenTileState>(),
                      );
                      return _WallScreenTile(
                        key: tileKey,
                        peer: peer,
                        onRemove: () => _removePeer(peer),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _layoutButton(
    _WallLayout layout,
    String label,
    String tooltip,
    bool isDark,
    Color accentColor,
    Color borderColor,
    Color secondaryText,
  ) {
    final active = _layout == layout;
    return Tooltip(
      message: tooltip,
      child: OutlinedButton(
        onPressed: () => setState(() => _layout = layout),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(52, 32),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          backgroundColor: active
              ? (isDark ? const Color(0x3D3B82F6) : const Color(0xF5EFF7FF))
              : Colors.transparent,
          foregroundColor: active ? accentColor : secondaryText,
          side: BorderSide(color: active ? accentColor : borderColor),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: Text(label, style: const TextStyle(fontSize: 12.5)),
      ),
    );
  }

  Widget _buildEmptyState(
      Color accentColor, Color primaryText, Color secondaryText) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: accentColor.withOpacity(0.12),
            ),
            child: Icon(Icons.grid_view_rounded, size: 36, color: accentColor),
          ),
          const SizedBox(height: 14),
          Text(
            '屏幕墙还没有设备',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: primaryText,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '点击下方按钮添加被控设备，即可在同一画面实时监控多台电脑',
            style: TextStyle(fontSize: 12.5, color: secondaryText),
          ),
          const SizedBox(height: 18),
          FilledButton.icon(
            onPressed: _showAddDialog,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('添加设备到屏幕墙'),
            style: FilledButton.styleFrom(
              backgroundColor: accentColor,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WallScreenTile extends StatefulWidget {
  final Peer peer;
  final VoidCallback onRemove;

  const _WallScreenTile({
    Key? key,
    required this.peer,
    required this.onRemove,
  }) : super(key: key);

  @override
  State<_WallScreenTile> createState() => _WallScreenTileState();
}

class _WallScreenTileState extends State<_WallScreenTile> {
  FFI? _ffi;
  String _status = 'idle'; // idle, connecting, connected, failed
  bool _openingControl = false;

  Future<void> connect() async {
    if (_status == 'connecting' || _status == 'connected') return;
    await _disposeSession();
    initSharedStates(widget.peer.id);
    final ffi = FFI(null);
    _ffi = ffi;
    setState(() => _status = 'connecting');

    ffi.imageModel.addCallbackOnFirstImage((_) {
      if (mounted) {
        setState(() => _status = 'connected');
      }
    });

    try {
      ffi.start(
        widget.peer.id,
        password: widget.peer.password.isEmpty ? null : widget.peer.password,
      );
      ffi.ffiModel.updateEventListener(ffi.sessionId, widget.peer.id);
    } catch (_) {
      if (mounted) {
        setState(() => _status = 'failed');
      }
    }
  }

  Future<void> disconnect() async {
    await _disposeSession();
    if (mounted) {
      setState(() => _status = 'idle');
    }
  }

  Future<void> _disposeSession() async {
    final ffi = _ffi;
    _ffi = null;
    if (ffi == null) return;
    try {
      await ffi.textureModel.onRemotePageDispose(true);
      ffi.imageModel.disposeImage();
      ffi.cursorModel.disposeImages();
      await ffi.close(closeSession: true);
    } catch (_) {}
  }

  Future<void> _openFullControlWindow() async {
    if (_openingControl) return;
    _openingControl = true;
    try {
      // Disconnect the tile's live preview first so the full control window
      // doesn't contend on the same peer.id session or double-encode video.
      if (_ffi != null || _status == 'connecting' || _status == 'connected') {
        await disconnect();
        await Future.delayed(const Duration(milliseconds: 180));
      }
      await rustDeskWinManager.newRemoteDesktop(
        widget.peer.id,
        password: widget.peer.password.isEmpty ? null : widget.peer.password,
      );
    } catch (_) {
      showToast('打开远程控制窗口失败');
    } finally {
      _openingControl = false;
    }
  }

  @override
  void dispose() {
    _disposeSession();
    super.dispose();
  }

  Widget _buildLiveVideo(FFI ffi, Color accentColor) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: ffi.imageModel),
        ChangeNotifierProvider.value(value: ffi.ffiModel),
      ],
      child: Consumer2<ImageModel, FfiModel>(
        builder: (context, imageModel, ffiModel, _) {
          final useTexture =
              imageModel.useTextureRender || ffiModel.pi.forceTextureRender;
          if (useTexture) {
            final curDisplay = ffiModel.pi.currentDisplay;
            final displayIdx = curDisplay < 0 ? 0 : curDisplay;
            final textureId = ffi.textureModel.getTextureId(displayIdx);
            final displays = ffiModel.pi.getCurDisplays();
            final double w = (displays.isNotEmpty && displays[0].width > 0)
                ? displays[0].width.toDouble()
                : 1920.0;
            final double h = (displays.isNotEmpty && displays[0].height > 0)
                ? displays[0].height.toDouble()
                : 1080.0;
            return Obx(() {
              final tid = textureId.value;
              if (tid < 0 || ffiModel.waitForFirstImage.value) {
                return _buildConnectingPlaceholder(accentColor);
              }
              return Container(
                color: Colors.black,
                alignment: Alignment.center,
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: SizedBox(
                    width: w,
                    height: h,
                    child: Texture(
                      textureId: tid,
                      filterQuality: FilterQuality.low,
                    ),
                  ),
                ),
              );
            });
          } else {
            final img = imageModel.image;
            if (img == null) {
              return _buildConnectingPlaceholder(accentColor);
            }
            return Container(
              color: Colors.black,
              alignment: Alignment.center,
              child: RawImage(
                image: img,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.low,
              ),
            );
          }
        },
      ),
    );
  }

  Widget _buildConnectingPlaceholder(Color accentColor) {
    return Container(
      color: const Color(0xFF1F1B18),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: accentColor,
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              '正在拉取实时远程画面...',
              style: TextStyle(fontSize: 12, color: Color(0xFFD6CBC2)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIdlePlaceholder(Color accentColor) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF1E2B42), Color(0xFF131C2D)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _status == 'failed'
                  ? Icons.error_outline_rounded
                  : Icons.play_circle_outline_rounded,
              size: 38,
              color: _status == 'failed'
                  ? const Color(0xFFEF4444)
                  : accentColor.withOpacity(0.9),
            ),
            const SizedBox(height: 8),
            Text(
              _status == 'failed' ? '连接失败，点击重试' : '点击开始实时预览画面',
              style: const TextStyle(fontSize: 12, color: Color(0xFFE7DDD4)),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardColor = isDark ? const Color(0xBA1D293E) : Colors.white;
    final borderColor =
        isDark ? const Color(0x3894B8E8) : const Color(0xD8D7E4F4);
    final accentColor =
        isDark ? const Color(0xFF60A5FA) : const Color(0xFF2575D6);
    final primaryText =
        isDark ? const Color(0xFFF1F5F9) : const Color(0xFF1E293B);
    final secondaryText =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

    final peer = widget.peer;
    final name = peer.alias.isEmpty ? formatID(peer.id) : peer.alias;
    final isLive = _status == 'connected';
    final isConnecting = _status == 'connecting';
    final statusColor = _status == 'failed'
        ? const Color(0xFFEF4444)
        : isLive
            ? const Color(0xFF10B981)
            : isConnecting
                ? const Color(0xFFF59E0B)
                : (peer.online
                    ? const Color(0xFF10B981)
                    : const Color(0xFF9CA3AF));
    final statusText = isLive
        ? '实时画面'
        : isConnecting
            ? '连接中'
            : _status == 'failed'
                ? '连接失败'
                : (peer.online ? '在线·待连接' : '离线');

    return Container(
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isLive ? accentColor.withOpacity(0.55) : borderColor,
          width: isLive ? 1.5 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? Colors.black.withOpacity(0.24)
                : const Color(0x106B3A0E),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Expanded(
            child: GestureDetector(
              onTap: () {
                if (_status == 'idle' || _status == 'failed') {
                  connect();
                }
              },
              onDoubleTap: _openFullControlWindow,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_ffi != null &&
                      (_status == 'connecting' || _status == 'connected'))
                    _buildLiveVideo(_ffi!, accentColor)
                  else
                    _buildIdlePlaceholder(accentColor),

                  // Top-left status badge
                  Positioned(
                    top: 8,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3.5),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.58),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: statusColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            statusText,
                            style: const TextStyle(
                              fontSize: 10.5,
                              color: Colors.white,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // Top-right action buttons with clear tooltips
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _overlayIconBtn(
                          tooltip: isLive || isConnecting
                              ? '断开此设备实时画面'
                              : '连接此设备实时画面',
                          icon: isLive || isConnecting
                              ? Icons.stop_rounded
                              : Icons.play_arrow_rounded,
                          onTap: isLive || isConnecting ? disconnect : connect,
                        ),
                        const SizedBox(width: 4),
                        _overlayIconBtn(
                          tooltip: '独立窗口打开并控制此设备',
                          icon: Icons.open_in_new_rounded,
                          onTap: _openFullControlWindow,
                        ),
                        const SizedBox(width: 4),
                        _overlayIconBtn(
                          tooltip: '将此设备移出屏幕墙',
                          icon: Icons.close_rounded,
                          onTap: widget.onRemove,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Footer Bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            color: cardColor,
            child: Row(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: const Color(0xFF344C70),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  padding: const EdgeInsets.all(4),
                  child: getPlatformImage(peer.platform, size: 18),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: primaryText,
                        ),
                      ),
                      Text(
                        formatID(peer.id),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: secondaryText),
                      ),
                    ],
                  ),
                ),
                Tooltip(
                  message: '打开独立远程控制窗口',
                  child: TextButton(
                    onPressed: _openFullControlWindow,
                    style: TextButton.styleFrom(
                      foregroundColor: accentColor,
                      minimumSize: const Size(0, 26),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('控制', style: TextStyle(fontSize: 12)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _overlayIconBtn({
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black.withOpacity(0.55),
        borderRadius: BorderRadius.circular(7),
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: onTap,
          child: SizedBox(
            width: 26,
            height: 26,
            child: Icon(icon, size: 15, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class _PeerPickerDialog extends StatefulWidget {
  final List<Peer> peers;
  final Set<String> selected;

  const _PeerPickerDialog({required this.peers, required this.selected});

  @override
  State<_PeerPickerDialog> createState() => _PeerPickerDialogState();
}

class _PeerPickerDialogState extends State<_PeerPickerDialog> {
  late final Set<String> _selected = {...widget.selected};

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('选择要加入屏幕墙的设备'),
      content: SizedBox(
        width: 420,
        height: 360,
        child: widget.peers.isEmpty
            ? const Center(child: Text('暂无可用设备（请先在主页连接过设备或开启局域网发现）'))
            : ListView.builder(
                itemCount: widget.peers.length,
                itemBuilder: (context, index) {
                  final peer = widget.peers[index];
                  final name =
                      peer.alias.isEmpty ? formatID(peer.id) : peer.alias;
                  return CheckboxListTile(
                    value: _selected.contains(peer.id),
                    onChanged: (value) => setState(() {
                      if (value == true) {
                        _selected.add(peer.id);
                      } else {
                        _selected.remove(peer.id);
                      }
                    }),
                    secondary: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: const Color(0xFF344C70),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      padding: const EdgeInsets.all(5),
                      child: getPlatformImage(peer.platform, size: 22),
                    ),
                    title: Text(name, overflow: TextOverflow.ellipsis),
                    subtitle: Text(formatID(peer.id)),
                    dense: true,
                  );
                },
              ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: () => Navigator.pop(context, _selected),
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF2575D6),
            foregroundColor: Colors.white,
          ),
          child: const Text('确定添加'),
        ),
      ],
    );
  }
}
