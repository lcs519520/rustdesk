import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/wanfeng_qr_connect.dart';
import 'package:flutter_hbb/desktop/widgets/liquid_glass.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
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
  final Set<String> _selectedIds = {};
  final Map<String, GlobalKey<_WallScreenTileState>> _tileKeys = {};
  bool _isFullscreen = false;
  bool _togglingFullscreen = false;
  Offset? _preFullscreenPosition;

  // Auto-Cruise (自动巡航) state
  bool _autoCruise = false;
  int _cruiseIntervalSecs = 10;
  int _currentPage = 0;
  Timer? _cruiseTimer;

  int get _pageSize {
    switch (_layout) {
      case _WallLayout.one:
        return 1;
      case _WallLayout.two:
        return 4;
      case _WallLayout.three:
        return 9;
      case _WallLayout.four:
        return 16;
      case _WallLayout.adaptive:
        return _wallPeers.isEmpty ? 1 : _wallPeers.length;
    }
  }

  int get _totalPages {
    if (_wallPeers.isEmpty) return 1;
    final ps = _pageSize;
    return (_wallPeers.length + ps - 1) ~/ ps;
  }

  List<Peer> get _visiblePeers {
    if (_wallPeers.isEmpty) return const [];
    final total = _totalPages;
    final page = _currentPage.clamp(0, total - 1);
    final start = page * _pageSize;
    final end = (start + _pageSize).clamp(0, _wallPeers.length);
    return _wallPeers.sublist(start, end);
  }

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
    final lanIds = gFFI.lanPeersModel.peers.map((p) => p.id).toSet();
    final selected = _wallPeers.map((peer) => peer.id).toSet();
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (context) => _PeerPickerDialog(
        peers: peers,
        selected: selected,
        lanIds: lanIds,
      ),
    );
    if (result == null) return;

    final removedIds = _wallPeers
        .where((p) => !result.contains(p.id))
        .map((p) => p.id)
        .toList();
    for (final id in removedIds) {
      await _tileKeys[id]?.currentState?.disconnect();
      _tileKeys.remove(id);
      _selectedIds.remove(id);
    }

    setState(() {
      _wallPeers
        ..clear()
        ..addAll(peers.where((peer) => result.contains(peer.id)));
      for (final peer in _wallPeers) {
        _tileKeys.putIfAbsent(peer.id, () => GlobalKey<_WallScreenTileState>());
      }
      _currentPage = _currentPage.clamp(0, _totalPages - 1);
    });
  }

  Future<void> _connectVisible() async {
    final visible = _visiblePeers;
    if (visible.isEmpty) {
      showToast('请先添加设备到屏幕墙');
      return;
    }
    for (final peer in visible) {
      _tileKeys[peer.id]?.currentState?.connect();
    }
  }

  Future<void> _disconnectAll() async {
    _stopAutoCruise(silent: true);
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
      _selectedIds.clear();
      _tileKeys.clear();
      _currentPage = 0;
    });
  }

  Future<void> _removePeer(Peer peer) async {
    await _tileKeys[peer.id]?.currentState?.disconnect();
    if (!mounted) return;
    setState(() {
      _wallPeers.removeWhere((item) => item.id == peer.id);
      _selectedIds.remove(peer.id);
      _tileKeys.remove(peer.id);
      _currentPage = _currentPage.clamp(0, _totalPages - 1);
    });
  }

  Future<void> _goToPage(int nextPage, {bool autoConnect = false}) async {
    final total = _totalPages;
    if (total <= 1) return;
    final target = ((nextPage % total) + total) % total;
    if (target == _currentPage) return;

    // Disconnect current page tiles before switching to save bandwidth/CPU
    for (final peer in _visiblePeers) {
      await _tileKeys[peer.id]?.currentState?.disconnect();
    }
    if (!mounted) return;
    setState(() => _currentPage = target);
    if (autoConnect) {
      await Future.delayed(const Duration(milliseconds: 160));
      if (!mounted) return;
      for (final peer in _visiblePeers) {
        _tileKeys[peer.id]?.currentState?.connect();
      }
    }
  }

  void _toggleAutoCruise() {
    if (_autoCruise) {
      _stopAutoCruise();
      return;
    }
    if (_wallPeers.isEmpty) {
      showToast('请先添加设备到屏幕墙');
      return;
    }
    if (_layout == _WallLayout.adaptive) {
      // Switch to 2x2 paged layout automatically when starting cruise on adaptive
      setState(() {
        _layout = _WallLayout.two;
        _currentPage = 0;
      });
    }
    setState(() => _autoCruise = true);
    _connectVisible();
    _restartCruiseTimer();
    showToast('已开启自动巡航（每 $_cruiseIntervalSecs 秒轮播一页）');
  }

  void _restartCruiseTimer() {
    _cruiseTimer?.cancel();
    if (!_autoCruise) return;
    _cruiseTimer = Timer.periodic(
      Duration(seconds: _cruiseIntervalSecs),
      (_) {
        if (!mounted || !_autoCruise) return;
        if (_totalPages > 1) {
          _goToPage(_currentPage + 1, autoConnect: true);
        }
      },
    );
  }

  void _stopAutoCruise({bool silent = false}) {
    _cruiseTimer?.cancel();
    _cruiseTimer = null;
    if (_autoCruise && mounted) {
      setState(() => _autoCruise = false);
      if (!silent) showToast('已停止自动巡航');
    }
  }

  void _toggleSelectAll() {
    setState(() {
      if (_selectedIds.length == _wallPeers.length) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(_wallPeers.map((p) => p.id));
      }
    });
  }

  List<Peer> _batchTargetPeers() {
    if (_selectedIds.isNotEmpty) {
      return _wallPeers.where((p) => _selectedIds.contains(p.id)).toList();
    }
    return List<Peer>.from(_wallPeers);
  }

  FFI? _activeFfiForPeer(String peerId) {
    return _tileKeys[peerId]?.currentState?.activeFfi;
  }

  Future<void> _openBatchFileDialog() async {
    final targets = _batchTargetPeers();
    if (targets.isEmpty) {
      showToast('请先添加或勾选要分发文件的设备');
      return;
    }
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => _BatchFileDialog(
        peers: targets,
        getLiveFfi: _activeFfiForPeer,
      ),
    );
  }

  Future<void> _openBatchAppDialog() async {
    final targets = _batchTargetPeers();
    if (targets.isEmpty) {
      showToast('请先添加或勾选要批量启动应用的设备');
      return;
    }
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => _BatchAppDialog(
        peers: targets,
        getLiveFfi: _activeFfiForPeer,
      ),
    );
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
    _cruiseTimer?.cancel();
    if (_isFullscreen) {
      _isFullscreen = false;
      _restoreLockedMainWindow();
    }
    super.dispose();
  }

  int _columnsFor(double width, int itemCount) {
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
        if (itemCount <= 1) return 1;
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

    final visiblePeers = _visiblePeers;
    final totalPages = _totalPages;
    final safePage = _currentPage.clamp(0, totalPages - 1);
    final selectedCount = _selectedIds.length;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: LiquidGlassBackdrop(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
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
                        '多机屏幕墙 · ${_wallPeers.length} 台${selectedCount > 0 ? "（已选 $selectedCount 台）" : ""}',
                        style: TextStyle(
                          color: primaryText,
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '双击任意画面独立单控 · 勾选设备可批量发文件/批量开应用',
                        style: TextStyle(
                          color: secondaryText,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                  const Spacer(),
                  if (_wallPeers.isNotEmpty) ...[
                    OutlinedButton.icon(
                      onPressed: _toggleSelectAll,
                      icon: Icon(
                        selectedCount == _wallPeers.length
                            ? Icons.deselect_rounded
                            : Icons.select_all_rounded,
                        size: 15,
                      ),
                      label: Text(
                          selectedCount == _wallPeers.length ? '取消全选' : '全选'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: primaryText,
                        side: BorderSide(color: borderColor),
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9)),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Tooltip(
                    message: '从最近/收藏/局域网列表选择设备加入屏幕墙',
                    child: FilledButton.icon(
                      onPressed: _showAddDialog,
                      icon: const Icon(Icons.add_rounded, size: 17),
                      label: const Text('添加设备'),
                      style: FilledButton.styleFrom(
                        backgroundColor: accentColor,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: '清空当前屏幕墙中的所有设备',
                    child: OutlinedButton.icon(
                      onPressed: _wallPeers.isEmpty ? null : _clearAll,
                      icon: const Icon(Icons.delete_outline_rounded, size: 15),
                      label: const Text('清空'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: secondaryText,
                        side: BorderSide(color: borderColor),
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9)),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Compact Dual-Function Toolbar
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: borderColor),
                ),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _layoutButton(_WallLayout.one, '1×1', '单屏放大', isDark,
                        accentColor, borderColor, secondaryText),
                    _layoutButton(_WallLayout.two, '2×2', '每页 4 台', isDark,
                        accentColor, borderColor, secondaryText),
                    _layoutButton(_WallLayout.three, '3×3', '每页 9 台', isDark,
                        accentColor, borderColor, secondaryText),
                    _layoutButton(_WallLayout.four, '4×4', '每页 16 台', isDark,
                        accentColor, borderColor, secondaryText),
                    _layoutButton(_WallLayout.adaptive, '自适应', '全部平铺', isDark,
                        accentColor, borderColor, secondaryText),
                    Container(
                      width: 1,
                      height: 20,
                      color: borderColor,
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                    ),
                    FilledButton.icon(
                      onPressed: _connectVisible,
                      icon: const Icon(Icons.play_arrow_rounded, size: 16),
                      label: const Text('连接', style: TextStyle(fontSize: 12)),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 30),
                        backgroundColor: accentColor,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _disconnectAll,
                      icon: const Icon(Icons.stop_rounded, size: 16),
                      label: const Text('断开', style: TextStyle(fontSize: 12)),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 30),
                        backgroundColor: const Color(0xFFD94A5B),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8)),
                      ),
                    ),
                    // Auto-Cruise Toggle + Interval
                    Tooltip(
                      message: '按页定时轮播监控屏幕墙中的全部设备',
                      child: OutlinedButton.icon(
                        onPressed: _toggleAutoCruise,
                        icon: Icon(
                          _autoCruise
                              ? Icons.pause_circle_outline_rounded
                              : Icons.autorenew_rounded,
                          size: 16,
                        ),
                        label: Text(
                          _autoCruise ? '巡航中' : '自动巡航',
                          style: const TextStyle(fontSize: 12),
                        ),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 30),
                          backgroundColor: _autoCruise
                              ? const Color(0xFF10B981).withOpacity(0.14)
                              : Colors.transparent,
                          foregroundColor: _autoCruise
                              ? const Color(0xFF059669)
                              : primaryText,
                          side: BorderSide(
                            color: _autoCruise
                                ? const Color(0xFF10B981)
                                : borderColor,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8)),
                        ),
                      ),
                    ),
                    Container(
                      height: 30,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      decoration: BoxDecoration(
                        border: Border.all(color: borderColor),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<int>(
                          value: _cruiseIntervalSecs,
                          isDense: true,
                          style: TextStyle(fontSize: 12, color: primaryText),
                          dropdownColor: cardColor,
                          items: const [
                            DropdownMenuItem(value: 5, child: Text('5秒')),
                            DropdownMenuItem(value: 10, child: Text('10秒')),
                            DropdownMenuItem(value: 15, child: Text('15秒')),
                            DropdownMenuItem(value: 30, child: Text('30秒')),
                          ],
                          onChanged: (v) {
                            if (v == null) return;
                            setState(() => _cruiseIntervalSecs = v);
                            if (_autoCruise) _restartCruiseTimer();
                          },
                        ),
                      ),
                    ),
                    if (totalPages > 1)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '上一页',
                            icon: const Icon(Icons.chevron_left_rounded,
                                size: 18),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                                minWidth: 26, minHeight: 28),
                            onPressed: () =>
                                _goToPage(safePage - 1, autoConnect: _autoCruise),
                          ),
                          Text(
                            '${safePage + 1}/$totalPages',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: primaryText,
                            ),
                          ),
                          IconButton(
                            tooltip: '下一页',
                            icon: const Icon(Icons.chevron_right_rounded,
                                size: 18),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                                minWidth: 26, minHeight: 28),
                            onPressed: () =>
                                _goToPage(safePage + 1, autoConnect: _autoCruise),
                          ),
                        ],
                      ),
                    Container(
                      width: 1,
                      height: 20,
                      color: borderColor,
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                    ),
                    // Batch File Push
                    Tooltip(
                      message: '将本地文件一键批量分发到已勾选（或全部）设备',
                      child: OutlinedButton.icon(
                        onPressed:
                            _wallPeers.isEmpty ? null : _openBatchFileDialog,
                        icon: const Icon(Icons.upload_file_rounded, size: 15),
                        label:
                            const Text('批量发文件', style: TextStyle(fontSize: 12)),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 30),
                          foregroundColor: accentColor,
                          side: BorderSide(color: accentColor.withOpacity(0.45)),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8)),
                        ),
                      ),
                    ),
                    // Batch App Launch
                    Tooltip(
                      message: '在已勾选（或全部）设备上批量打开应用或网页',
                      child: OutlinedButton.icon(
                        onPressed:
                            _wallPeers.isEmpty ? null : _openBatchAppDialog,
                        icon: const Icon(Icons.rocket_launch_rounded, size: 15),
                        label:
                            const Text('批量开应用', style: TextStyle(fontSize: 12)),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 30),
                          foregroundColor: const Color(0xFF7C3AED),
                          side: BorderSide(
                              color: const Color(0xFF7C3AED).withOpacity(0.45)),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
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
                          size: 16,
                        ),
                        label: Text(
                          _isFullscreen ? '退出全屏' : '全屏',
                          style: const TextStyle(fontSize: 12),
                        ),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 30),
                          foregroundColor: primaryText,
                          side: BorderSide(color: borderColor),
                          padding: const EdgeInsets.symmetric(horizontal: 9),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8)),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Live Video Grid
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    if (visiblePeers.isEmpty) {
                      return _buildEmptyState(
                          accentColor, primaryText, secondaryText);
                    }
                    final columns =
                        _columnsFor(constraints.maxWidth, visiblePeers.length);
                    return GridView.builder(
                      padding: EdgeInsets.zero,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                        childAspectRatio: columns == 1 ? 1.7 : 1.45,
                      ),
                      itemCount: visiblePeers.length,
                      itemBuilder: (context, index) {
                        final peer = visiblePeers[index];
                        final tileKey = _tileKeys.putIfAbsent(
                          peer.id,
                          () => GlobalKey<_WallScreenTileState>(),
                        );
                        final isSelected = _selectedIds.contains(peer.id);
                        return _WallScreenTile(
                          key: tileKey,
                          peer: peer,
                          selected: isSelected,
                          onToggleSelected: () {
                            setState(() {
                              if (isSelected) {
                                _selectedIds.remove(peer.id);
                              } else {
                                _selectedIds.add(peer.id);
                              }
                            });
                          },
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
        onPressed: () {
          setState(() {
            _layout = layout;
            _currentPage = 0;
          });
        },
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(44, 30),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          backgroundColor: active
              ? (isDark ? const Color(0x3D3B82F6) : const Color(0xF5EFF7FF))
              : Colors.transparent,
          foregroundColor: active ? accentColor : secondaryText,
          side: BorderSide(color: active ? accentColor : borderColor),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: Text(label, style: const TextStyle(fontSize: 12)),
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
            '添加被控设备即可开启多机实时监控、自动巡航、批量发文件与批量开应用',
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
                  borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ],
      ),
    );
  }
}

class _WallScreenTile extends StatefulWidget {
  final Peer peer;
  final bool selected;
  final VoidCallback onToggleSelected;
  final VoidCallback onRemove;

  const _WallScreenTile({
    Key? key,
    required this.peer,
    required this.selected,
    required this.onToggleSelected,
    required this.onRemove,
  }) : super(key: key);

  @override
  State<_WallScreenTile> createState() => _WallScreenTileState();
}

class _WallScreenTileState extends State<_WallScreenTile> {
  FFI? _ffi;
  String _status = 'idle'; // idle, connecting, connected, failed
  bool _openingControl = false;

  FFI? get activeFfi => _status == 'connected' ? _ffi : null;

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
          color: widget.selected
              ? accentColor
              : (isLive ? accentColor.withOpacity(0.55) : borderColor),
          width: widget.selected ? 2.0 : (isLive ? 1.5 : 1),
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

          // Footer Bar with Selection Checkbox
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            color: cardColor,
            child: Row(
              children: [
                SizedBox(
                  width: 24,
                  height: 24,
                  child: Checkbox(
                    value: widget.selected,
                    onChanged: (_) => widget.onToggleSelected(),
                    activeColor: accentColor,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                const SizedBox(width: 4),
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: const Color(0xFF344C70),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  padding: const EdgeInsets.all(3.5),
                  child: getPlatformImage(peer.platform, size: 17),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: primaryText,
                        ),
                      ),
                      Text(
                        formatID(peer.id),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10.5, color: secondaryText),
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
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                    ),
                    child: const Text('单控', style: TextStyle(fontSize: 12)),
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

Future<FFI?> _ensureSessionForBatch(
  Peer peer,
  FFI? Function(String peerId) getLiveFfi,
  void Function(bool isTemp, FFI? ffi) onAcquired,
) async {
  final existing = getLiveFfi(peer.id);
  if (existing != null) {
    onAcquired(false, existing);
    return existing;
  }
  initSharedStates(peer.id);
  final ffi = FFI(null);
  final ready = Completer<bool>();
  ffi.imageModel.addCallbackOnFirstImage((_) {
    if (!ready.isCompleted) ready.complete(true);
  });
  try {
    ffi.start(
      peer.id,
      password: peer.password.isEmpty ? null : peer.password,
    );
    ffi.ffiModel.updateEventListener(ffi.sessionId, peer.id);
    final ok = await ready.future
        .timeout(const Duration(seconds: 7), onTimeout: () => false);
    if (!ok) {
      await ffi.close(closeSession: true);
      onAcquired(true, null);
      return null;
    }
    onAcquired(true, ffi);
    return ffi;
  } catch (_) {
    try {
      await ffi.close(closeSession: true);
    } catch (_) {}
    onAcquired(true, null);
    return null;
  }
}

class _BatchFileDialog extends StatefulWidget {
  final List<Peer> peers;
  final FFI? Function(String peerId) getLiveFfi;

  const _BatchFileDialog({required this.peers, required this.getLiveFfi});

  @override
  State<_BatchFileDialog> createState() => _BatchFileDialogState();
}

class _BatchFileDialogState extends State<_BatchFileDialog> {
  final List<String> _localPaths = [];
  bool _useAutoDesktop = true;
  final _customDirCtrl = TextEditingController(text: r'C:\Users\Public\Desktop');
  bool _running = false;
  final Map<String, String> _peerStatus = {};
  int _actSeed = 7000;

  @override
  void initState() {
    super.initState();
    for (final p in widget.peers) {
      _peerStatus[p.id] = '待发送';
    }
  }

  @override
  void dispose() {
    _customDirCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickFiles() async {
    final res = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (res == null) return;
    setState(() {
      for (final f in res.files) {
        if (f.path != null && !_localPaths.contains(f.path!)) {
          _localPaths.add(f.path!);
        }
      }
    });
  }

  Future<void> _runBatchSend() async {
    if (_localPaths.isEmpty) {
      showToast('请先选择要分发的本地文件');
      return;
    }
    setState(() => _running = true);

    await Future.wait(widget.peers.map((peer) async {
      if (!mounted) return;
      setState(() => _peerStatus[peer.id] = '连接中...');
      bool isTemp = false;
      FFI? ffi;
      await _ensureSessionForBatch(peer, widget.getLiveFfi, (t, f) {
        isTemp = t;
        ffi = f;
      });
      if (ffi == null) {
        if (mounted) setState(() => _peerStatus[peer.id] = '连接失败');
        return;
      }
      try {
        var targetDir = _customDirCtrl.text.trim();
        if (_useAutoDesktop || targetDir.isEmpty) {
          final reqId =
              'desk_${peer.id}_${DateTime.now().millisecondsSinceEpoch}';
          final cmd = jsonEncode({'id': reqId, 'action': 'get_desktop_dir'});
          bind.sessionSendChat(
              sessionId: ffi!.sessionId, text: '\x01WF_CMD:$cmd');
          final res = await WanFengCommandBus.waitFor(reqId,
              timeout: const Duration(seconds: 4));
          targetDir = (res != null && res.ok && res.msg.isNotEmpty)
              ? res.msg
              : r'C:\Users\Public\Desktop';
        }
        final sep = targetDir.contains('/') && !targetDir.contains('\\')
            ? '/'
            : '\\';
        final cleanDir = targetDir.endsWith(sep)
            ? targetDir.substring(0, targetDir.length - 1)
            : targetDir;
        if (mounted) {
          setState(() => _peerStatus[peer.id] = '下发中 (${_localPaths.length} 个文件)...');
        }
        for (final localPath in _localPaths) {
          final fileName =
              localPath.split(RegExp(r'[/\\]')).where((e) => e.isNotEmpty).last;
          final remotePath = '$cleanDir$sep$fileName';
          _actSeed++;
          bind.sessionSendFiles(
            sessionId: ffi!.sessionId,
            actId: _actSeed,
            path: localPath,
            to: remotePath,
            fileNum: 0,
            includeHidden: false,
            isRemote: false,
            isDir: FileSystemEntity.isDirectorySync(localPath),
          );
        }
        if (isTemp) {
          // Give transfer pipeline time to complete small/medium push before closing temp handle
          await Future.delayed(const Duration(seconds: 4));
          await ffi!.close(closeSession: true);
        }
        if (mounted) {
          setState(() => _peerStatus[peer.id] = '✅ 已下发至 $cleanDir');
        }
      } catch (e) {
        if (isTemp && ffi != null) {
          try {
            await ffi!.close(closeSession: true);
          } catch (_) {}
        }
        if (mounted) setState(() => _peerStatus[peer.id] = '❌ 失败: $e');
      }
    }));

    if (mounted) {
      setState(() => _running = false);
      showToast('批量文件下发流程已执行完成');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('批量发文件 · ${widget.peers.length} 台设备'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                FilledButton.icon(
                  onPressed: _running ? null : _pickFiles,
                  icon: const Icon(Icons.folder_open_rounded, size: 16),
                  label: const Text('选择本地文件'),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF2575D6),
                    foregroundColor: Colors.white,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _localPaths.isEmpty
                        ? '尚未选择文件'
                        : '已选 ${_localPaths.length} 个文件',
                    style: const TextStyle(fontSize: 12.5),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (_localPaths.isNotEmpty && !_running)
                  TextButton(
                    onPressed: () => setState(() => _localPaths.clear()),
                    child: const Text('清空'),
                  ),
              ],
            ),
            if (_localPaths.isNotEmpty) ...[
              const SizedBox(height: 6),
              Container(
                constraints: const BoxConstraints(maxHeight: 72),
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey.withOpacity(0.3)),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: ListView(
                  shrinkWrap: true,
                  children: _localPaths
                      .map((p) => Text(
                            p,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11.5),
                          ))
                      .toList(),
                ),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Checkbox(
                  value: _useAutoDesktop,
                  onChanged: _running
                      ? null
                      : (v) => setState(() => _useAutoDesktop = v ?? true),
                ),
                const Text('自动发送到各电脑桌面（Desktop）',
                    style: TextStyle(fontSize: 12.5)),
              ],
            ),
            if (!_useAutoDesktop)
              TextField(
                controller: _customDirCtrl,
                enabled: !_running,
                decoration: const InputDecoration(
                  labelText: '目标目录路径',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 190),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: widget.peers.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (_, idx) {
                  final peer = widget.peers[idx];
                  final name =
                      peer.alias.isEmpty ? formatID(peer.id) : peer.alias;
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(name, style: const TextStyle(fontSize: 12.5)),
                    subtitle: Text(
                      _peerStatus[peer.id] ?? '',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _running ? null : () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        FilledButton(
          onPressed: _running ? null : _runBatchSend,
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF2575D6),
            foregroundColor: Colors.white,
          ),
          child: Text(_running ? '分发中...' : '开始批量发送'),
        ),
      ],
    );
  }
}

class _BatchAppDialog extends StatefulWidget {
  final List<Peer> peers;
  final FFI? Function(String peerId) getLiveFfi;

  const _BatchAppDialog({required this.peers, required this.getLiveFfi});

  @override
  State<_BatchAppDialog> createState() => _BatchAppDialogState();
}

class _BatchAppDialogState extends State<_BatchAppDialog> {
  final _targetCtrl = TextEditingController();
  final _argsCtrl = TextEditingController();
  bool _running = false;
  final Map<String, String> _peerStatus = {};

  static const _presets = <Map<String, String>>[
    {'label': '记事本', 'target': 'notepad.exe'},
    {'label': '计算器', 'target': 'calc.exe'},
    {'label': 'Edge 浏览器', 'target': 'msedge.exe'},
    {'label': '任务管理器', 'target': 'taskmgr.exe'},
    {'label': '资源管理器', 'target': 'explorer.exe'},
    {'label': '命令行', 'target': 'cmd.exe'},
  ];

  @override
  void initState() {
    super.initState();
    for (final p in widget.peers) {
      _peerStatus[p.id] = '待执行';
    }
  }

  @override
  void dispose() {
    _targetCtrl.dispose();
    _argsCtrl.dispose();
    super.dispose();
  }

  Future<void> _runBatchLaunch() async {
    final target = _targetCtrl.text.trim();
    final args = _argsCtrl.text.trim();
    if (target.isEmpty) {
      showToast('请输入或选择要启动的程序/网址');
      return;
    }
    setState(() => _running = true);

    await Future.wait(widget.peers.map((peer) async {
      if (!mounted) return;
      setState(() => _peerStatus[peer.id] = '连接中...');
      bool isTemp = false;
      FFI? ffi;
      await _ensureSessionForBatch(peer, widget.getLiveFfi, (t, f) {
        isTemp = t;
        ffi = f;
      });
      if (ffi == null) {
        if (mounted) setState(() => _peerStatus[peer.id] = '❌ 连接失败');
        return;
      }
      try {
        final reqId = 'app_${peer.id}_${DateTime.now().millisecondsSinceEpoch}';
        final cmd = jsonEncode({
          'id': reqId,
          'action': 'open_app',
          'target': target,
          'args': args,
        });
        if (mounted) setState(() => _peerStatus[peer.id] = '指令已发送...');
        bind.sessionSendChat(
            sessionId: ffi!.sessionId, text: '\x01WF_CMD:$cmd');
        final res = await WanFengCommandBus.waitFor(reqId,
            timeout: const Duration(seconds: 6));
        if (mounted) {
          if (res == null) {
            setState(() => _peerStatus[peer.id] = '⚠️ 未收到回执（被控端需更新至新版）');
          } else if (res.ok) {
            setState(() => _peerStatus[peer.id] = '✅ ${res.msg}');
          } else {
            setState(() => _peerStatus[peer.id] = '❌ ${res.msg}');
          }
        }
      } catch (e) {
        if (mounted) setState(() => _peerStatus[peer.id] = '❌ 失败: $e');
      } finally {
        if (isTemp && ffi != null) {
          try {
            await ffi!.close(closeSession: true);
          } catch (_) {}
        }
      }
    }));

    if (mounted) {
      setState(() => _running = false);
      showToast('批量打开应用指令已执行完成');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('批量打开应用 · ${widget.peers.length} 台设备'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('快捷应用：', style: TextStyle(fontSize: 12)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: _presets
                  .map((item) => ActionChip(
                        label: Text(item['label']!,
                            style: const TextStyle(fontSize: 12)),
                        onPressed: _running
                            ? null
                            : () {
                                setState(
                                    () => _targetCtrl.text = item['target']!);
                              },
                      ))
                  .toList(),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _targetCtrl,
              enabled: !_running,
              decoration: const InputDecoration(
                labelText: '程序名 / 完整路径 / 网址',
                hintText: r'如 notepad.exe、https://www.baidu.com 或 C:\...\WeChat.exe',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _argsCtrl,
              enabled: !_running,
              decoration: const InputDecoration(
                labelText: '附加参数（可选）',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 190),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: widget.peers.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (_, idx) {
                  final peer = widget.peers[idx];
                  final name =
                      peer.alias.isEmpty ? formatID(peer.id) : peer.alias;
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(name, style: const TextStyle(fontSize: 12.5)),
                    subtitle: Text(
                      _peerStatus[peer.id] ?? '',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _running ? null : () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        FilledButton(
          onPressed: _running ? null : _runBatchLaunch,
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF7C3AED),
            foregroundColor: Colors.white,
          ),
          child: Text(_running ? '执行中...' : '一键批量启动'),
        ),
      ],
    );
  }
}

class _PeerPickerDialog extends StatefulWidget {
  final List<Peer> peers;
  final Set<String> selected;
  final Set<String> lanIds;

  const _PeerPickerDialog({
    required this.peers,
    required this.selected,
    required this.lanIds,
  });

  @override
  State<_PeerPickerDialog> createState() => _PeerPickerDialogState();
}

class _PeerPickerDialogState extends State<_PeerPickerDialog> {
  late final Set<String> _selected = {...widget.selected};

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          const Expanded(child: Text('选择要加入屏幕墙的设备')),
          if (widget.lanIds.isNotEmpty)
            TextButton.icon(
              onPressed: () {
                setState(() => _selected.addAll(widget.lanIds));
              },
              icon: const Icon(Icons.wifi_tethering_rounded, size: 16),
              label: Text('全选局域网 (${widget.lanIds.length})',
                  style: const TextStyle(fontSize: 12)),
            ),
        ],
      ),
      content: SizedBox(
        width: 440,
        height: 360,
        child: widget.peers.isEmpty
            ? const Center(child: Text('暂无可用设备（请先在主页连接过设备或开启局域网发现）'))
            : ListView.builder(
                itemCount: widget.peers.length,
                itemBuilder: (context, index) {
                  final peer = widget.peers[index];
                  final name =
                      peer.alias.isEmpty ? formatID(peer.id) : peer.alias;
                  final isLan = widget.lanIds.contains(peer.id);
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
                    title: Row(
                      children: [
                        Expanded(
                            child: Text(name, overflow: TextOverflow.ellipsis)),
                        if (isLan)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: const Color(0xFF10B981).withOpacity(0.15),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: const Text(
                              '局域网',
                              style: TextStyle(
                                  fontSize: 10.5, color: Color(0xFF059669)),
                            ),
                          ),
                      ],
                    ),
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
