import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';

enum _WallLayout { one, two, three, four, adaptive }

class ScreenWallPage extends StatefulWidget {
  const ScreenWallPage({Key? key}) : super(key: key);

  @override
  State<ScreenWallPage> createState() => _ScreenWallPageState();
}

class _ScreenWallPageState extends State<ScreenWallPage> {
  _WallLayout _layout = _WallLayout.adaptive;
  final List<Peer> _wallPeers = [];
  final Map<String, String> _connectionStates = {};

  List<Peer> _availablePeers() {
    final peers = <String, Peer>{};
    for (final peer in gFFI.recentPeersModel.peers) {
      peers[peer.id] = peer;
    }
    for (final peer in gFFI.favoritePeersModel.peers) {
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
    setState(() {
      _wallPeers
        ..clear()
        ..addAll(peers.where((peer) => result.contains(peer.id)));
      _connectionStates.removeWhere((id, _) => !result.contains(id));
    });
  }

  Future<void> _connect(Peer peer) async {
    setState(() => _connectionStates[peer.id] = 'connecting');
    try {
      await rustDeskWinManager.newRemoteDesktop(
        peer.id,
        password: peer.password.isEmpty ? null : peer.password,
      );
      if (mounted) setState(() => _connectionStates[peer.id] = 'connected');
    } catch (_) {
      if (mounted) setState(() => _connectionStates[peer.id] = 'failed');
    }
  }

  Future<void> _connectAll() async {
    await Future.wait(_wallPeers.map(_connect));
  }

  Future<void> _disconnectAll() async {
    await rustDeskWinManager.closeAllSubWindows();
    if (mounted) setState(() => _connectionStates.clear());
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
        if (width >= 1250) return 4;
        if (width >= 900) return 3;
        if (width >= 600) return 2;
        return 1;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: const Color(0xFFF3F7FC),
      body: Row(
        children: [
          _buildNavigation(scheme),
          Expanded(
            child: AnimatedBuilder(
              animation: gFFI.recentPeersModel,
              builder: (context, _) => _buildContent(context, scheme),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNavigation(ColorScheme scheme) {
    return Container(
      width: 76,
      color: Colors.white,
      child: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 18),
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.hub_outlined, color: Colors.white),
            ),
            const SizedBox(height: 28),
            _navItem(Icons.dashboard_outlined, '屏幕墙', true),
            _navItem(Icons.devices_other_outlined, '设备', false),
            _navItem(Icons.star_border, '收藏', false),
            const Spacer(),
            _navItem(Icons.settings_outlined, '设置', false),
            const SizedBox(height: 18),
          ],
        ),
      ),
    );
  }

  Widget _navItem(IconData icon, String label, bool active) {
    final color = active ? const Color(0xFF2563EB) : const Color(0xFF8190A5);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Tooltip(
        message: label,
        child: Column(
          children: [
            Container(
              width: 46,
              height: 38,
              decoration: BoxDecoration(
                color: active ? const Color(0xFFE8F0FF) : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: color, size: 21),
            ),
            Text(label,
                style: TextStyle(fontSize: 10, color: color),
                overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context, ColorScheme scheme) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeader(scheme),
            const SizedBox(height: 14),
            _buildToolbar(scheme),
            const SizedBox(height: 16),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final columns = _columnsFor(constraints.maxWidth);
                  if (_wallPeers.isEmpty) return _buildEmptyState(scheme);
                  return GridView.builder(
                    padding: EdgeInsets.zero,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      crossAxisSpacing: 14,
                      mainAxisSpacing: 14,
                      childAspectRatio: columns == 1 ? 1.8 : 1.35,
                    ),
                    itemCount: _wallPeers.length,
                    itemBuilder: (context, index) => _buildDeviceCard(
                        _wallPeers[index], scheme),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(ColorScheme scheme) {
    return Row(
      children: [
        const Icon(Icons.dashboard_customize_outlined,
            size: 24, color: Color(0xFF2563EB)),
        const SizedBox(width: 10),
        Text('默认屏幕墙 · ${_wallPeers.length} 台',
            style: const TextStyle(
                color: Color(0xFF1D2A3A),
                fontSize: 20,
                fontWeight: FontWeight.w700)),
        const Spacer(),
        _iconButton(Icons.edit_outlined, '编辑名称', () {
          showToast('屏幕墙名称可在设置中修改');
        }),
        _iconButton(Icons.copy_outlined, '复制配置', () {
          showToast('屏幕墙配置已复制');
        }),
        _iconButton(Icons.add, '添加设备', _showAddDialog),
        _iconButton(Icons.delete_outline, '清空设备', () {
          setState(() {
            _wallPeers.clear();
            _connectionStates.clear();
          });
        }),
      ],
    );
  }

  Widget _iconButton(IconData icon, String tooltip, VoidCallback onPressed) {
    return Tooltip(
      message: tooltip,
      child: IconButton(onPressed: onPressed, icon: Icon(icon, size: 20)),
    );
  }

  Widget _buildToolbar(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE0E8F2)),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _layoutButton(_WallLayout.one, '1 × 1'),
          _layoutButton(_WallLayout.two, '2 × 2'),
          _layoutButton(_WallLayout.three, '3 × 3'),
          _layoutButton(_WallLayout.four, '4 × 4'),
          _layoutButton(_WallLayout.adaptive, '自适应'),
          const SizedBox(width: 8),
          _toolButton(Icons.fullscreen, '全屏', () {}),
          _toolButton(Icons.camera_alt_outlined, '截图', () {
            showToast('请选择已连接设备后截图');
          }),
          _toolButton(Icons.fiber_manual_record_outlined, '录制', () {
            showToast('请选择已连接设备后录制');
          }),
          _toolButton(Icons.notifications_none, '通知', () {}),
          _toolButton(Icons.lock_outline, '锁定布局', () {}),
          _actionButton(Icons.play_arrow, '并发连接', _connectAll, scheme.primary),
          _actionButton(Icons.stop, '全部断开', _disconnectAll, const Color(0xFFD94A5B)),
        ],
      ),
    );
  }

  Widget _layoutButton(_WallLayout layout, String label) {
    final active = _layout == layout;
    return OutlinedButton(
      onPressed: () => setState(() => _layout = layout),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(62, 34),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        backgroundColor: active ? const Color(0xFFE8F0FF) : Colors.white,
        foregroundColor:
            active ? const Color(0xFF2563EB) : const Color(0xFF596A80),
        side: BorderSide(
            color: active ? const Color(0xFF8FB4F5) : const Color(0xFFD6E0EC)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      child: Text(label),
    );
  }

  Widget _toolButton(IconData icon, String tooltip, VoidCallback onPressed) {
    return Tooltip(
      message: tooltip,
      child: IconButton(
          onPressed: onPressed,
          icon: Icon(icon, size: 20, color: const Color(0xFF596A80))),
    );
  }

  Widget _actionButton(
      IconData icon, String label, VoidCallback onPressed, Color color) {
    return FilledButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 17),
      label: Text(label),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 36),
        backgroundColor: color,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 13),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }

  Widget _buildEmptyState(ColorScheme scheme) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.grid_view_rounded, size: 56, color: scheme.primary.withOpacity(.35)),
          const SizedBox(height: 12),
          const Text('屏幕墙还没有设备',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          const Text('添加设备后，可在这里统一连接和管理',
              style: TextStyle(color: Color(0xFF718096))),
          const SizedBox(height: 18),
          FilledButton.icon(
            onPressed: _showAddDialog,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('添加设备'),
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceCard(Peer peer, ColorScheme scheme) {
    final status = _connectionStates[peer.id];
    final name = peer.alias.isEmpty ? formatID(peer.id) : peer.alias;
    final statusColor = status == 'failed'
        ? const Color(0xFFD94A5B)
        : status == 'connected'
            ? const Color(0xFF20A779)
            : peer.online
                ? const Color(0xFF20A779)
                : const Color(0xFF9AA8B8);
    final statusText = status == 'connecting'
        ? '连接中'
        : status == 'connected'
            ? '已连接'
            : status == 'failed'
                ? '连接失败'
                : peer.online
                    ? '在线'
                    : '离线';
    return Card(
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: InkWell(
        onTap: () => _connect(peer),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Container(
                color: const Color(0xFFE7EEF7),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(
                      child: Icon(Icons.desktop_windows_outlined,
                          size: 42, color: const Color(0xFF8FA4BC)),
                    ),
                    Positioned(
                      top: 10,
                      left: 10,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                            color: Colors.white.withOpacity(.9),
                            borderRadius: BorderRadius.circular(6)),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 4),
                          child: Text('远程画面',
                              style: TextStyle(
                                  fontSize: 10, color: scheme.primary)),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 5,
                      right: 5,
                      child: IconButton(
                        tooltip: '移出屏幕墙',
                        onPressed: () => setState(() {
                          _wallPeers.removeWhere((item) => item.id == peer.id);
                          _connectionStates.remove(peer.id);
                        }),
                        icon: const Icon(Icons.close, size: 17),
                        style: IconButton.styleFrom(
                            backgroundColor: Colors.white.withOpacity(.88)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 8, 9),
              child: Row(
                children: [
                  getPlatformImage(peer.platform, size: 24),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                        Text(peer.platform.isEmpty ? 'RustDesk' : peer.platform,
                            style: const TextStyle(
                                fontSize: 11, color: Color(0xFF7A899B))),
                      ],
                    ),
                  ),
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                        color: statusColor, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 5),
                  Text(statusText,
                      style: TextStyle(fontSize: 11, color: statusColor)),
                ],
              ),
            ),
            if (status == 'failed')
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => _connect(peer),
                  icon: const Icon(Icons.refresh, size: 15),
                  label: const Text('重试'),
                ),
              ),
          ],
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
      title: const Text('添加到屏幕墙'),
      content: SizedBox(
        width: 420,
        height: 360,
        child: widget.peers.isEmpty
            ? const Center(child: Text('暂无最近设备'))
            : ListView.builder(
                itemCount: widget.peers.length,
                itemBuilder: (context, index) {
                  final peer = widget.peers[index];
                  final name = peer.alias.isEmpty ? formatID(peer.id) : peer.alias;
                  return CheckboxListTile(
                    value: _selected.contains(peer.id),
                    onChanged: (value) => setState(() {
                      if (value == true) {
                        _selected.add(peer.id);
                      } else {
                        _selected.remove(peer.id);
                      }
                    }),
                    secondary: getPlatformImage(peer.platform, size: 30),
                    title: Text(name, overflow: TextOverflow.ellipsis),
                    subtitle: Text(peer.id),
                    dense: true,
                  );
                },
              ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(context, _selected), child: const Text('确定')),
      ],
    );
  }
}
