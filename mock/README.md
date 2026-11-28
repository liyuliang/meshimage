# 本地 Mock 多节点演练环境（2GB / 3GB / 4GB / 5GB / 6GB）

本目录用于在单机上模拟 5 个不同地区、不同硬盘配额（`2GB`、`3GB`、`4GB`、`5GB`、`6GB`）的异构 `storage-agent` 节点，并通过控制面**邀请链接**受控接入集群。

## 目录说明
- `node-2gb/`：限制使用本机 **2 GB** 空间（端口 `:9091`，地区 `cn-east`，`HDD`）
- `node-3gb/`：限制使用本机 **3 GB** 空间（端口 `:9092`，地区 `cn-south`，`SSD`）
- `node-4gb/`：限制使用本机 **4 GB** 空间（端口 `:9093`，地区 `cn-west`，`NVME`）
- `node-5gb/`：限制使用本机 **5 GB** 空间（端口 `:9094`，地区 `cn-north`，`SSD`）
- `node-6gb/`：限制使用本机 **6 GB** 空间（端口 `:9095`，地区 `ap-east`，`NVME`）
- `new-invite.ps1`：调用控制面 `POST /api/v1/nodes/invites` 生成节点加入邀请链接

## 快速启动步骤

### 1. 启动控制面
```powershell
cd server
go run ./cmd/control-plane
```

### 2. 生成邀请链接（可生成 1 个多次使用，或为每个节点单独生成）
```powershell
# 生成一个可使用 3 次的邀请链接（或分别生成 3 个单次链接）
$invite = .\mock\new-invite.ps1 -MaxUses 3
```

### 3. 在 3 个终端分别输入邀请链接启动模拟节点
```powershell
.\mock\node-2gb\start.ps1 -InviteUrl $invite
.\mock\node-3gb\start.ps1 -InviteUrl $invite
.\mock\node-4gb\start.ps1 -InviteUrl $invite
```

### 4. 查看已注册节点
```powershell
Invoke-RestMethod http://127.0.0.1:8080/api/v1/nodes | ConvertTo-Json -Depth 4
```
