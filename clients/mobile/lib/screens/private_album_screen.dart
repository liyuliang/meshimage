import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../services/transfer_manager.dart';
import '../theme/ios_theme.dart';
import '../widgets/cached_media_image.dart';
import '../widgets/fast_draggable_scrollbar.dart';
import 'asset_viewer_screen.dart';

class PrivateAlbumHelper {
  static Future<bool> promptSetPin(
    BuildContext context,
    MeshImageApiClient api, {
    bool requireOldPin = false,
  }) async {
    final oldCtrl = TextEditingController();
    final pinCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? errText;
    bool busy = false;

    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (ctx, setDlgState) => CupertinoAlertDialog(
          title: Text(
            requireOldPin
                ? IOSTheme.tr('修改私密相册密码', 'Change Private Password')
                : IOSTheme.tr('设置私密相册密码', 'Set Private Password'),
          ),
          content: Column(
            children: [
              const SizedBox(height: 8),
              if (requireOldPin) ...[
                CupertinoTextField(
                  controller: oldCtrl,
                  obscureText: true,
                  placeholder: IOSTheme.tr('当前密码', 'Current password'),
                ),
                const SizedBox(height: 8),
              ],
              CupertinoTextField(
                controller: pinCtrl,
                obscureText: true,
                placeholder: IOSTheme.tr('新密码（至少4位）', 'New password (4+ chars)'),
              ),
              const SizedBox(height: 8),
              CupertinoTextField(
                controller: confirmCtrl,
                obscureText: true,
                placeholder: IOSTheme.tr('确认密码', 'Confirm password'),
              ),
              if (errText != null) ...[
                const SizedBox(height: 6),
                Text(errText!, style: const TextStyle(color: IOSTheme.dangerRed, fontSize: 12)),
              ],
            ],
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: busy ? null : () => Navigator.of(dlgCtx).pop(false),
              child: Text(IOSTheme.tr('取消', 'Cancel')),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: busy
                  ? null
                  : () async {
                      final p1 = pinCtrl.text.trim();
                      final p2 = confirmCtrl.text.trim();
                      if (p1.length < 4) {
                        setDlgState(() => errText = IOSTheme.tr('密码至少 4 位', 'At least 4 characters'));
                        return;
                      }
                      if (p1 != p2) {
                        setDlgState(() => errText = IOSTheme.tr('两次密码不一致', 'Passwords do not match'));
                        return;
                      }
                      setDlgState(() {
                        busy = true;
                        errText = null;
                      });
                      try {
                        await api.setPrivateAlbumPin(
                          pin: p1,
                          oldPin: requireOldPin ? oldCtrl.text.trim() : null,
                        );
                        if (dlgCtx.mounted) Navigator.of(dlgCtx).pop(true);
                      } catch (e) {
                        setDlgState(() {
                          busy = false;
                          errText = requireOldPin
                              ? IOSTheme.tr('原密码错误或设置失败', 'Invalid current password')
                              : IOSTheme.tr('设置失败：$e', 'Failed: $e');
                        });
                      }
                    },
              child: busy
                  ? const CupertinoActivityIndicator()
                  : Text(IOSTheme.tr('确定', 'Save')),
            ),
          ],
        ),
      ),
    );
    oldCtrl.dispose();
    pinCtrl.dispose();
    confirmCtrl.dispose();
    return ok == true;
  }

  static Future<bool> promptUnlock(BuildContext context, MeshImageApiClient api) async {
    final pinCtrl = TextEditingController();
    String? errText;
    bool busy = false;

    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (ctx, setDlgState) => CupertinoAlertDialog(
          title: Text(IOSTheme.tr('解锁私密相册', 'Unlock Private Album')),
          content: Column(
            children: [
              const SizedBox(height: 8),
              CupertinoTextField(
                controller: pinCtrl,
                obscureText: true,
                autofocus: true,
                placeholder: IOSTheme.tr('请输入私密相册密码', 'Enter password'),
              ),
              if (errText != null) ...[
                const SizedBox(height: 6),
                Text(errText!, style: const TextStyle(color: IOSTheme.dangerRed, fontSize: 12)),
              ],
            ],
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: busy ? null : () => Navigator.of(dlgCtx).pop(false),
              child: Text(IOSTheme.tr('取消', 'Cancel')),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: busy
                  ? null
                  : () async {
                      final p = pinCtrl.text.trim();
                      if (p.isEmpty) return;
                      setDlgState(() {
                        busy = true;
                        errText = null;
                      });
                      try {
                        await api.unlockPrivateAlbum(p);
                        if (dlgCtx.mounted) Navigator.of(dlgCtx).pop(true);
                      } catch (_) {
                        setDlgState(() {
                          busy = false;
                          errText = IOSTheme.tr('密码错误', 'Incorrect password');
                        });
                      }
                    },
              child: busy
                  ? const CupertinoActivityIndicator()
                  : Text(IOSTheme.tr('解锁', 'Unlock')),
            ),
          ],
        ),
      ),
    );
    pinCtrl.dispose();
    return ok == true;
  }

  static Future<void> openPrivateAlbum(
    BuildContext context,
    MeshImageApiClient api,
    int userId,
    Future<void> Function() onMutated,
  ) async {
    bool hasPin = false;
    try {
      final st = await api.getPrivateAlbumStatus();
      hasPin = st.hasPin;
    } catch (_) {}
    if (!context.mounted) return;

    final unlocked = hasPin ? await promptUnlock(context, api) : await promptSetPin(context, api);
    if (!unlocked || !context.mounted) return;

    await Navigator.of(context).push(
      CupertinoPageRoute(
        builder: (_) => PrivateAlbumScreen(
          api: api,
          userId: userId,
          onMutated: onMutated,
        ),
      ),
    );
  }

  static Future<bool> moveAssetsToPrivate(
    BuildContext context,
    MeshImageApiClient api,
    List<int> assetIds,
  ) async {
    if (assetIds.isEmpty) return false;
    bool hasPin = false;
    try {
      final st = await api.getPrivateAlbumStatus();
      hasPin = st.hasPin;
    } catch (_) {}
    if (!context.mounted) return false;
    if (!hasPin) {
      final setOk = await promptSetPin(context, api);
      if (!setOk) return false;
    }
    await api.setAssetsPrivate(assetIds: assetIds, isPrivate: true);
    return true;
  }
}

class PrivateAlbumScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;
  final Future<void> Function() onMutated;

  const PrivateAlbumScreen({
    super.key,
    required this.api,
    required this.userId,
    required this.onMutated,
  });

  @override
  State<PrivateAlbumScreen> createState() => _PrivateAlbumScreenState();
}

class _PrivateAlbumScreenState extends State<PrivateAlbumScreen> {
  final ScrollController _scrollCtrl = ScrollController();
  final Set<int> _selectedIds = {};
  List<MediaAsset> _items = [];
  bool _loading = true;
  bool _selectMode = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.api.listPrivateAssets();
      if (!mounted) return;
      setState(() => _items = list);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _lockAndExit() {
    widget.api.lockPrivateAlbum();
    Navigator.of(context).pop();
  }

  Future<void> _moveOutSelected() async {
    if (_selectedIds.isEmpty) return;
    final ids = _selectedIds.toList();
    await widget.api.setAssetsPrivate(assetIds: ids, isPrivate: false);
    if (!mounted) return;
    setState(() {
      _items.removeWhere((a) => _selectedIds.contains(a.id));
      _selectedIds.clear();
      _selectMode = false;
    });
    await widget.onMutated();
  }

  Future<void> _deleteSelected() async {
    if (_selectedIds.isEmpty) return;
    await widget.api.batchDelete(_selectedIds.toList());
    if (!mounted) return;
    setState(() {
      _items.removeWhere((a) => _selectedIds.contains(a.id));
      _selectedIds.clear();
      _selectMode = false;
    });
    await widget.onMutated();
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
        middle: Text(
          IOSTheme.tr('私密相册', 'Private Album'),
          style: TextStyle(color: IOSTheme.textPrimary),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_items.isNotEmpty)
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minSize: 28,
                onPressed: () {
                  setState(() {
                    _selectMode = !_selectMode;
                    _selectedIds.clear();
                  });
                },
                child: Text(
                  _selectMode ? IOSTheme.tr('完成', 'Done') : IOSTheme.tr('选择', 'Select'),
                  style: const TextStyle(color: IOSTheme.accentBlue, fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              minSize: 28,
              onPressed: () => PrivateAlbumHelper.promptSetPin(context, widget.api, requireOldPin: true),
              child: const Icon(CupertinoIcons.key, size: 18),
            ),
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              minSize: 28,
              onPressed: _lockAndExit,
              child: const Icon(CupertinoIcons.lock_fill, size: 18),
            ),
          ],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _loading
                  ? const Center(child: CupertinoActivityIndicator())
                  : _error != null
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_error!, style: TextStyle(color: IOSTheme.textDim, fontSize: 13)),
                              const SizedBox(height: 8),
                              CupertinoButton(
                                onPressed: _load,
                                child: Text(IOSTheme.tr('重试', 'Retry')),
                              ),
                            ],
                          ),
                        )
                      : _items.isEmpty
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(CupertinoIcons.lock_shield, size: 42, color: IOSTheme.textFaint),
                                  const SizedBox(height: 10),
                                  Text(
                                    IOSTheme.tr('暂无私密照片', 'No private photos'),
                                    style: TextStyle(color: IOSTheme.textDim, fontSize: 14),
                                  ),
                                ],
                              ),
                            )
                          : FastDraggableScrollbar(
                              controller: _scrollCtrl,
                              labelBuilder: (frac) {
                                final idx = (frac * (_items.length - 1)).round().clamp(0, _items.length - 1);
                                final dt = _items[idx].displayTime;
                                return '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
                              },
                              child: GridView.builder(
                                controller: _scrollCtrl,
                                padding: const EdgeInsets.all(2),
                                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  mainAxisSpacing: 2,
                                  crossAxisSpacing: 2,
                                ),
                                itemCount: _items.length,
                                itemBuilder: (ctx, idx) {
                                  final asset = _items[idx];
                                  final selected = _selectedIds.contains(asset.id);
                                  return GestureDetector(
                                    onTap: () {
                                      if (_selectMode) {
                                        setState(() {
                                          if (selected) {
                                            _selectedIds.remove(asset.id);
                                          } else {
                                            _selectedIds.add(asset.id);
                                          }
                                        });
                                        return;
                                      }
                                      Navigator.of(context).push(
                                        CupertinoPageRoute(
                                          builder: (_) => AssetViewerScreen(
                                            api: widget.api,
                                            assets: _items,
                                            initialIndex: idx,
                                            onDeleted: (deletedId) async {
                                              if (!mounted) return;
                                              setState(() => _items.removeWhere((e) => e.id == deletedId));
                                              await widget.onMutated();
                                            },
                                          ),
                                        ),
                                      );
                                    },
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        CachedMediaImage(
                                          url: widget.api.thumbnailUrl(asset.id, variant: 'thumb_sm'),
                                          headers: widget.api.authHeaders,
                                          cacheKey: asset.thumbCacheKey(widget.api.baseUrl, variant: 'thumb_sm'),
                                          fit: BoxFit.cover,
                                          placeholder: Container(color: IOSTheme.bgElev),
                                          errorBuilder: (_) => Container(color: IOSTheme.bgElev),
                                        ),
                                        if (_selectMode)
                                          Positioned(
                                            top: 5,
                                            right: 5,
                                            child: Container(
                                              width: 22,
                                              height: 22,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                color: selected ? IOSTheme.accentBlue : CupertinoColors.black.withOpacity(0.45),
                                                border: Border.all(color: CupertinoColors.white, width: 1.4),
                                              ),
                                              child: selected
                                                  ? const Icon(CupertinoIcons.check_mark, size: 13, color: CupertinoColors.white)
                                                  : null,
                                            ),
                                          ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ),
            ),
            if (_selectMode)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: IOSTheme.barBackground,
                  border: Border(top: BorderSide(color: IOSTheme.border, width: 0.6)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      IOSTheme.tr('已选 ${_selectedIds.length}', '${_selectedIds.length}'),
                      style: TextStyle(color: IOSTheme.textDim, fontSize: 12),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minSize: 30,
                          color: IOSTheme.accentBlue,
                          borderRadius: BorderRadius.circular(16),
                          onPressed: _selectedIds.isEmpty ? null : _moveOutSelected,
                          child: Text(
                            IOSTheme.tr('移出私密', 'Unhide'),
                            style: const TextStyle(color: CupertinoColors.white, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 6),
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minSize: 30,
                          color: IOSTheme.okGreen,
                          borderRadius: BorderRadius.circular(16),
                          onPressed: _selectedIds.isEmpty
                              ? null
                              : () async {
                                  final chosen = _items.where((a) => _selectedIds.contains(a.id)).toList();
                                  for (final a in chosen) {
                                    await TransferManager.instance.enqueueDownload(api: widget.api, asset: a);
                                  }
                                  if (mounted) {
                                    setState(() {
                                      _selectMode = false;
                                      _selectedIds.clear();
                                    });
                                  }
                                },
                          child: Text(
                            IOSTheme.tr('下载', 'Save'),
                            style: const TextStyle(color: CupertinoColors.white, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 6),
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minSize: 30,
                          color: IOSTheme.dangerRed,
                          borderRadius: BorderRadius.circular(16),
                          onPressed: _selectedIds.isEmpty ? null : _deleteSelected,
                          child: Text(
                            IOSTheme.tr('删除', 'Delete'),
                            style: const TextStyle(color: CupertinoColors.white, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
