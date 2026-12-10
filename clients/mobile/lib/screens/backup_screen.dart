import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../services/backup_sync_service.dart';
import '../theme/ios_theme.dart';
import 'local_picker_screen.dart';

class BackupScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;

  const BackupScreen({
    super.key,
    required this.api,
    required this.userId,
  });

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  String _status = '';
  bool _running = false;
  BackupSyncSettings _syncSettings = const BackupSyncSettings();

  @override
  void initState() {
    super.initState();
    _status = IOSTheme.tr('就绪', 'Ready');
    _initSyncSettings();
  }

  Future<void> _initSyncSettings() async {
    final s = await BackupSyncService.instance.loadSettings();
    await BackupSyncService.instance.bindAndMaybeAutoSync(api: widget.api, userId: widget.userId);
    if (mounted) setState(() => _syncSettings = s);
  }

  Future<void> _setSyncSettings(BackupSyncSettings next) async {
    setState(() => _syncSettings = next);
    await BackupSyncService.instance.updateSettings(next);
  }

  Future<void> _runIncrementalBackup() async {
    if (!await BackupSyncService.confirmSyncOnCurrentNetwork(context)) {
      return;
    }
    setState(() {
      _running = true;
      _status = IOSTheme.tr('检查中...', 'Checking...');
    });
    try {
      await BackupSyncService.instance.runIncrementalBackup(
        api: widget.api,
        userId: widget.userId,
        onStatus: (msg) {
          if (mounted) setState(() => _status = msg);
        },
      );
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Widget _buildSyncOptionRow({
    required String label,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(fontSize: 13, color: IOSTheme.textPrimary)),
          CupertinoSwitch(
            value: value,
            activeColor: IOSTheme.accentBlue,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
        leading: Text(
          IOSTheme.tr('备份', 'Backup'),
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
        ),
      ),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            IOSTheme.card(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      IOSTheme.brandMark(size: 46, radius: 14),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              IOSTheme.tr('自动备份', 'Auto Backup'),
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              IOSTheme.tr('保留拍摄信息', 'Keeps metadata'),
                              style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: IOSTheme.bgBase,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: IOSTheme.border, width: 0.8),
                    ),
                    child: Text(_status, style: TextStyle(fontSize: 12, color: IOSTheme.textDim)),
                  ),
                  const SizedBox(height: 12),
                  _buildSyncOptionRow(
                    label: IOSTheme.tr('新照片自动同步', 'Auto Sync New'),
                    value: _syncSettings.autoSyncNewMedia,
                    onChanged: _running ? null : (v) => _setSyncSettings(_syncSettings.copyWith(autoSyncNewMedia: v)),
                  ),
                  _buildSyncOptionRow(
                    label: IOSTheme.tr('同步截图', 'Screenshots'),
                    value: _syncSettings.syncScreenshots,
                    onChanged: _running ? null : (v) => _setSyncSettings(_syncSettings.copyWith(syncScreenshots: v)),
                  ),
                  _buildSyncOptionRow(
                    label: IOSTheme.tr('同步文档类图片', 'Documents'),
                    value: _syncSettings.syncDocuments,
                    onChanged: _running ? null : (v) => _setSyncSettings(_syncSettings.copyWith(syncDocuments: v)),
                  ),
                  _buildSyncOptionRow(
                    label: IOSTheme.tr('同步证件照', 'ID Cards'),
                    value: _syncSettings.syncIdCards,
                    onChanged: _running ? null : (v) => _setSyncSettings(_syncSettings.copyWith(syncIdCards: v)),
                  ),
                  const SizedBox(height: 12),
                  IOSTheme.primaryGradientButton(
                    label: IOSTheme.tr('全部备份', 'Back Up All'),
                    icon: CupertinoIcons.cloud_upload,
                    busy: _running,
                    onPressed: _runIncrementalBackup,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            GestureDetector(
              onTap: () {
                Navigator.of(context).push(
                  CupertinoPageRoute(
                    builder: (_) => LocalPickerScreen(api: widget.api, userId: widget.userId),
                  ),
                );
              },
              child: IOSTheme.card(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: IOSTheme.accentBlue.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(CupertinoIcons.photo_fill_on_rectangle_fill, color: IOSTheme.accentBlue, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            IOSTheme.tr('自选上传', 'Pick & Upload'),
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            IOSTheme.tr('选择本地媒体', 'Choose media'),
                            style: TextStyle(fontSize: 12, color: IOSTheme.textFaint),
                          ),
                        ],
                      ),
                    ),
                    const CupertinoListTileChevron(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
