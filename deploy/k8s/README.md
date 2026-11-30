# MeshImage Kubernetes 部署指南

本目录包含将 MeshImage Web 服务（`meshimage-admin` 与 `MyPhoto`）及 PostgreSQL 部署到 Kubernetes 集群的完整清单：

- `00-namespace.yaml`：创建独立命名空间 `meshimage`
- `01-config-secret.yaml`：环境变量与密钥模板（**部署前请务必修改默认密码与 `MESHIMAGE_JWT_SECRET` / `MESHIMAGE_MASTER_KEY`**）
- `02-postgres.yaml`：PostgreSQL 16 StatefulSet 与 10Gi PVC（用于持久化用户账号、初始管理员密码哈希、配额与相册元数据）
- `03-control-plane.yaml`：控制面 Deployment 及两个完全隔离的 Service：
  - `meshimage-admin`（`:8080`）：管理员控制台（节点、云存储、用户与配额管理、Logto 配置）
  - `myphoto`（`:8081`）：普通用户个人相册端（仅暴露个人媒体与备份接口，管理接口返回 `404`）
- `04-ingress.yaml`：分别将 `admin.meshimage.local` 路由至 `meshimage-admin:8080`，将 `myphoto.meshimage.local` 路由至 `myphoto:8081`

## 快速部署

```bash
# 1. 先编辑 01-config-secret.yaml 中的数据库密码与 JWT/AES 密钥
# 2. 使用 kustomize 一键应用
kubectl apply -k deploy/k8s/

# 3. 查看 Pod 与首次初始化的管理员日志
kubectl -n meshimage get pods,svc,ingress
kubectl -n meshimage logs deployment/meshimage-control-plane | grep INIT
```
