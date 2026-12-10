import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../services/transfer_manager.dart';
import '../theme/ios_theme.dart';

String _fmtBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB'];
  var val = bytes.toDouble();
  var idx = 0;
  while (val >= 1024 && idx < units.length - 1) {
    val /= 1024;
    idx++;
  }
  return '${idx == 0 ? val.toStringAsFixed(0) : val.toStringAsFixed(1)} ${units[idx]}';
}

String _fmtSpeed(double bps) {
  if (bps <= 0) return '';
  return '${_fmtBytes(bps.round())}/s';
}

class TransfersScreen extends StatefulWidget {
  final MeshImageApiClient api;

  const TransfersScreen({super.key, required this.api});

  @override
  State<TransfersScreen> createState() => _TransfersScreenState();
}

class _TransfersScreenState extends State<TransfersScreen> {
  String _tab = 'all'; // all | upload | download
  bool _selectMode = false;
  final Set<String> _selectedIds = {};

  @override
  void initState() {
    super.initState();
    TransferManager.instance.ensureInitialized(widget.api);
  }

  void _toggleSelectAll(List<TransferTask> filtered) {
    final allSel = filtered.isNotEmpty && filtered.every((t) => _selectedIds.contains(t.id));
    setState(() {
      if (allSel) {
        _selectedIds.clear();
      } else {
        _selectedIds.addAll(filtered.map((t) => t.id));
      }
    });
  }

  Future<void> _batchRemove() async {
    final ids = _selectedIds.toList();
    for (final id in ids) {
      await TransferManager.instance.removeTask(id);
    }
    if (mounted) {
      setState(() {
        _selectedIds.clear();
        _selectMode = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: TransferManager.instance,
      builder: (context, _) {
        final all = TransferManager.instance.tasks;
        final filtered = all.where((t) {
          if (_tab == 'upload') return t.direction == TransferDirection.upload;
          if (_tab == 'download') return t.direction == TransferDirection.download;
          return true;
        }).toList();

        final activeCnt = TransferManager.instance.activeCount;
        final completedCnt = all.where((t) => t.status == TransferStatus.completed).length;
        final pausedCnt = filtered.where((t) => t.status == TransferStatus.paused).length;
        final failedCnt = filtered.where((t) => t.status == TransferStatus.failed).length;
        final tabDir = _tab == 'upload'
            ? TransferDirection.upload
            : (_tab == 'download' ? TransferDirection.download : null);

        return CupertinoPageScaffold(
          backgroundColor: IOSTheme.bgBase,
          navigationBar: CupertinoNavigationBar(
            backgroundColor: IOSTheme.barBackground,
            border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  IOSTheme.tr('传输', 'Transfers'),
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                ),
                const SizedBox(width: 8),
                if (activeCnt > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: IOSTheme.accentBlue.withOpacity(0.18),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '$activeCnt',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: IOSTheme.accentBlue),
                    ),
                  ),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (filtered.isNotEmpty)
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
                if (completedCnt > 0)
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    minSize: 28,
                    onPressed: TransferManager.instance.clearCompleted,
                    child: Text(IOSTheme.tr('清理', 'Clear'), style: const TextStyle(fontSize: 13)),
                  ),
              ],
            ),
          ),
          child: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                  child: CupertinoSlidingSegmentedControl<String>(
                    groupValue: _tab,
                    backgroundColor: IOSTheme.bgElev,
                    thumbColor: IOSTheme.bgPanel,
                    children: {
                      'all': Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        child: Text(IOSTheme.tr('全部 (${all.length})', 'All (${all.length})'), style: const TextStyle(fontSize: 12)),
                      ),
                      'upload': Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        child: Text(IOSTheme.tr('上传', 'Uploads'), style: const TextStyle(fontSize: 12)),
                      ),
                      'download': Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        child: Text(IOSTheme.tr('下载', 'Downloads'), style: const TextStyle(fontSize: 12)),
                      ),
                    },
                    onValueChanged: (v) {
                      if (v != null) setState(() => _tab = v);
                    },
                  ),
                ),
                if (pausedCnt > 0)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: IOSTheme.accentBlue.withOpacity(0.10),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: IOSTheme.accentBlue.withOpacity(0.35), width: 0.8),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            IOSTheme.tr('$pausedCnt 项已暂停', '$pausedCnt paused'),
                            style: const TextStyle(fontSize: 12, color: IOSTheme.accentBlue, fontWeight: FontWeight.w600),
                          ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                            minSize: 28,
                            color: IOSTheme.accentBlue,
                            borderRadius: BorderRadius.circular(14),
                            onPressed: () => TransferManager.instance.resumeAllPaused(widget.api, tabDir),
                            child: Text(
                              IOSTheme.tr('全部续传 ($pausedCnt)', 'Resume All ($pausedCnt)'),
                              style: const TextStyle(fontSize: 12, color: CupertinoColors.white, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (failedCnt > 0)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: IOSTheme.dangerRed.withOpacity(0.10),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: IOSTheme.dangerRed.withOpacity(0.35), width: 0.8),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            IOSTheme.tr('$failedCnt 项失败', '$failedCnt failed'),
                            style: const TextStyle(fontSize: 12, color: IOSTheme.dangerRed, fontWeight: FontWeight.w600),
                          ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                            minSize: 28,
                            color: IOSTheme.accentBlue,
                            borderRadius: BorderRadius.circular(14),
                            onPressed: () => TransferManager.instance.retryFailed(widget.api, tabDir),
                            child: Text(
                              IOSTheme.tr('重试 ($failedCnt)', 'Retry ($failedCnt)'),
                              style: const TextStyle(fontSize: 12, color: CupertinoColors.white, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: IOSTheme.card(
                            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 30),
                            color: IOSTheme.bgPanel,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 52,
                                  height: 52,
                                  decoration: BoxDecoration(
                                    color: IOSTheme.accentBlue.withOpacity(0.14),
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  child: const Icon(CupertinoIcons.arrow_up_arrow_down, color: IOSTheme.accentBlue, size: 24),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  IOSTheme.tr('暂无传输', 'No Transfers'),
                                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  IOSTheme.tr('暂无任务', 'No tasks'),
                                  style: TextStyle(fontSize: 12, color: IOSTheme.textFaint),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(14, 6, 14, 28),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 10),
                          itemBuilder: (context, idx) => _buildTaskCard(filtered[idx]),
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
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minSize: 30,
                          color: IOSTheme.bgElev,
                          borderRadius: BorderRadius.circular(14),
                          onPressed: () => _toggleSelectAll(filtered),
                          child: Text(
                            (filtered.isNotEmpty && filtered.every((t) => _selectedIds.contains(t.id)))
                                ? IOSTheme.tr('取消全选', 'Deselect All')
                                : IOSTheme.tr('全选', 'Select All'),
                            style: const TextStyle(color: IOSTheme.accentBlue, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              minSize: 30,
                              color: IOSTheme.bgElev,
                              borderRadius: BorderRadius.circular(14),
                              onPressed: _selectedIds.isEmpty
                                  ? null
                                  : () {
                                      for (final id in _selectedIds) {
                                        TransferManager.instance.pauseTask(id);
                                      }
                                    },
                              child: Text(IOSTheme.tr('暂停', 'Pause'), style: const TextStyle(color: IOSTheme.archiveAmber, fontSize: 12)),
                            ),
                            const SizedBox(width: 6),
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              minSize: 30,
                              color: IOSTheme.accentBlue,
                              borderRadius: BorderRadius.circular(14),
                              onPressed: _selectedIds.isEmpty
                                  ? null
                                  : () {
                                      for (final id in _selectedIds) {
                                        TransferManager.instance.resumeTask(id, widget.api);
                                      }
                                    },
                              child: Text(IOSTheme.tr('续传', 'Resume'), style: const TextStyle(color: CupertinoColors.white, fontSize: 12)),
                            ),
                            const SizedBox(width: 6),
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              minSize: 30,
                              color: IOSTheme.dangerRed,
                              borderRadius: BorderRadius.circular(14),
                              onPressed: _selectedIds.isEmpty ? null : _batchRemove,
                              child: Text(
                                IOSTheme.tr('移除(${_selectedIds.length})', 'Remove'),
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
      },
    );
  }

  Widget _buildTaskCard(TransferTask t) {
    final isUp = t.direction == TransferDirection.upload;
    final pct = (t.progress * 100).round();
    final speed = _fmtSpeed(t.speedBytesPerSec);

    Color statusColor;
    String statusText;
    switch (t.status) {
      case TransferStatus.queued:
        statusColor = IOSTheme.textDim;
        statusText = IOSTheme.tr('等待中', 'Queued');
        break;
      case TransferStatus.running:
        statusColor = IOSTheme.accentBlue;
        statusText = isUp ? IOSTheme.tr('上传中', 'Uploading') : IOSTheme.tr('下载中', 'Downloading');
        break;
      case TransferStatus.paused:
        statusColor = IOSTheme.archiveAmber;
        statusText = IOSTheme.tr('已暂停', 'Paused');
        break;
      case TransferStatus.completed:
        statusColor = IOSTheme.okGreen;
        statusText = IOSTheme.tr('已完成', 'Done');
        break;
      case TransferStatus.failed:
        statusColor = IOSTheme.dangerRed;
        statusText = IOSTheme.tr('失败', 'Failed');
        break;
    }

    final isSelected = _selectedIds.contains(t.id);
    return GestureDetector(
      onTap: _selectMode
          ? () => setState(() {
                if (isSelected) {
                  _selectedIds.remove(t.id);
                } else {
                  _selectedIds.add(t.id);
                }
              })
          : null,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: IOSTheme.bgPanel,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: (_selectMode && isSelected) ? IOSTheme.accentBlue : IOSTheme.border,
            width: (_selectMode && isSelected) ? 1.5 : 0.9,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (_selectMode)
                  Container(
                    width: 20,
                    height: 20,
                    margin: const EdgeInsets.only(right: 10),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isSelected ? IOSTheme.accentBlue : CupertinoColors.transparent,
                      border: Border.all(
                        color: isSelected ? IOSTheme.accentBlue : IOSTheme.borderStrong,
                        width: 1.5,
                      ),
                    ),
                    child: isSelected
                        ? const Icon(CupertinoIcons.check_mark, size: 12, color: CupertinoColors.white)
                        : null,
                  ),
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: (isUp ? IOSTheme.accentBlue : IOSTheme.accentPurple).withOpacity(0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  isUp ? CupertinoIcons.arrow_up : CupertinoIcons.arrow_down,
                  size: 16,
                  color: isUp ? IOSTheme.accentBlue : IOSTheme.accentPurple,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.filename,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_fmtBytes(t.transferredBytes)} / ${_fmtBytes(t.totalBytes)}'
                      '${isUp && t.totalChunks > 1 ? ' · ${IOSTheme.tr('分片', 'Chunks')} ${t.uploadedChunks.length}/${t.totalChunks}' : ''}'
                      '${!isUp && t.status == TransferStatus.completed && t.relativePath.isNotEmpty ? ' · ${t.relativePath}' : ''}'
                      '${speed.isNotEmpty ? ' · $speed' : ''}',
                      style: TextStyle(fontSize: 11, color: IOSTheme.textFaint),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  t.status == TransferStatus.running ? '$statusText $pct%' : statusText,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: statusColor),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 6,
              color: IOSTheme.bgBase,
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: t.progress,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: t.status == TransferStatus.failed
                          ? const [IOSTheme.dangerRed, IOSTheme.dangerRed]
                          : t.status == TransferStatus.completed
                              ? const [IOSTheme.okGreen, IOSTheme.okGreen]
                              : const [IOSTheme.accentBlue, IOSTheme.accentPurple],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (t.error.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(t.error, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: IOSTheme.dangerRed)),
          ],
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (t.status == TransferStatus.running || t.status == TransferStatus.queued)
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minSize: 28,
                  onPressed: () => TransferManager.instance.pauseTask(t.id),
                  child: Text(IOSTheme.tr('暂停', 'Pause'), style: const TextStyle(fontSize: 12, color: IOSTheme.archiveAmber)),
                ),
              if (t.status == TransferStatus.paused || t.status == TransferStatus.failed)
                CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minSize: 28,
                  onPressed: () => TransferManager.instance.resumeTask(t.id, widget.api),
                  child: Text(
                    t.status == TransferStatus.failed ? IOSTheme.tr('重试', 'Retry') : IOSTheme.tr('续传', 'Resume'),
                    style: const TextStyle(fontSize: 12, color: IOSTheme.accentBlue, fontWeight: FontWeight.w600),
                  ),
                ),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minSize: 28,
                onPressed: () => TransferManager.instance.removeTask(t.id),
                child: Text(IOSTheme.tr('移除', 'Remove'), style: TextStyle(fontSize: 12, color: IOSTheme.textFaint)),
              ),
            ],
          ),
          ],
        ),
      ),
    );
  }
}
