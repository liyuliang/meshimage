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

  @override
  void initState() {
    super.initState();
    TransferManager.instance.ensureInitialized(widget.api);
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
            trailing: completedCnt > 0
                ? CupertinoButton(
                    padding: EdgeInsets.zero,
                    minSize: 28,
                    onPressed: TransferManager.instance.clearCompleted,
                    child: Text(IOSTheme.tr('清理', 'Clear'), style: const TextStyle(fontSize: 13)),
                  )
                : null,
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
                                  IOSTheme.tr('暂无传输任务', 'No Transfers'),
                                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  IOSTheme.tr('支持分片上传与 Range 断点续传', 'Chunked resumable uploads & downloads'),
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

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: IOSTheme.bgPanel,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: IOSTheme.border, width: 0.9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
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
    );
  }
}
