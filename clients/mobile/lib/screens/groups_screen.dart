import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../theme/ios_theme.dart';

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
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
        middle: Text(IOSTheme.tr('群组', 'Groups'), style: TextStyle(color: IOSTheme.textPrimary)),
      ),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            IOSTheme.card(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    IOSTheme.tr('新建共享相册群组', 'New Shared Album'),
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                  ),
                  const SizedBox(height: 12),
                  CupertinoTextField(
                    controller: _groupNameCtrl,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    placeholder: IOSTheme.tr('群组名称', 'Group name'),
                    style: TextStyle(color: IOSTheme.textPrimary, fontSize: 14),
                    decoration: BoxDecoration(
                      color: IOSTheme.bgBase,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: IOSTheme.borderStrong, width: 0.9),
                    ),
                    clearButtonMode: OverlayVisibilityMode.editing,
                  ),
                  const SizedBox(height: 14),
                  IOSTheme.primaryGradientButton(
                    label: IOSTheme.tr('创建群组', 'Create Group'),
                    icon: CupertinoIcons.person_add,
                    onPressed: _createGroup,
                  ),
                ],
              ),
            ),
            if (_result.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: IOSTheme.card(
                  padding: const EdgeInsets.all(12),
                  child: Text(_result, style: TextStyle(color: IOSTheme.textDim, fontSize: 13)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
