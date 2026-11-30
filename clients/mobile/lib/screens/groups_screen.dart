import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';

class GroupsScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;

  const GroupsScreen({super.key, required this.api, required this.userId});

  @override
  State<GroupsScreen> createState() => _GroupsScreenState();
}

class _GroupsScreenState extends State<GroupsScreen> {
  final _groupNameCtrl = TextEditingController(text: '家庭相册');
  String _result = '';

  Future<void> _createGroup() async {
    try {
      final res = await widget.api.createGroup(creatorId: widget.userId, name: _groupNameCtrl.text.trim());
      setState(() => _result = '群组已创建: ID=${res['id'] ?? res['ID']}');
    } catch (e) {
      setState(() => _result = '创建失败: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      navigationBar: const CupertinoNavigationBar(middle: Text('共享群组')),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            CupertinoListSection.insetGrouped(
              header: const Text('创建零拷贝共享群组'),
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: CupertinoTextField(
                    controller: _groupNameCtrl,
                    placeholder: '群组名称',
                    clearButtonMode: OverlayVisibilityMode.editing,
                  ),
                ),
                CupertinoListTile(
                  title: const Text('创建家庭群组', style: TextStyle(color: CupertinoColors.activeBlue)),
                  trailing: const CupertinoListTileChevron(),
                  onTap: _createGroup,
                ),
              ],
            ),
            if (_result.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(_result, style: const TextStyle(color: CupertinoColors.secondaryLabel)),
              ),
          ],
        ),
      ),
    );
  }
}
