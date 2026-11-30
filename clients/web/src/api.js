/**
 * MeshImage Web API Client
 * Aligns with server/internal/gateway/native/router.go endpoints.
 */
export class MeshImageClient {
  constructor(baseUrl = 'http://127.0.0.1:8080', token = '') {
    this.baseUrl = baseUrl.replace(/\/$/, '');
    this.token = token;
  }

  setToken(token) {
    this.token = token || '';
  }

  async request(path, options = {}) {
    const headers = { ...(options.headers || {}) };
    if (this.token) {
      headers['Authorization'] = `Bearer ${this.token}`;
    }
    if (options.json !== undefined) {
      headers['Content-Type'] = 'application/json';
      options.body = JSON.stringify(options.json);
      delete options.json;
    }
    const res = await fetch(`${this.baseUrl}${path}`, { ...options, headers });
    const text = await res.text();
    let data = null;
    try {
      data = text ? JSON.parse(text) : null;
    } catch {
      data = { raw: text };
    }
    if (!res.ok) {
      const err = new Error(data?.error || `HTTP ${res.status}`);
      err.status = res.status;
      err.payload = data;
      throw err;
    }
    return data;
  }

  // Auth & Users
  login(userId, username, deviceId = 'web-console', password = '') {
    return this.request('/app/v1/auth/login', {
      method: 'POST',
      json: { user_id: Number(userId), username, password, device_id: deviceId },
    });
  }

  getOIDCConfig() {
    return this.request('/app/v1/auth/oidc/config');
  }

  saveOIDCConfig(payload) {
    return this.request('/app/v1/auth/oidc/config', {
      method: 'PUT',
      json: payload,
    });
  }

  exchangeOIDCCode(code, redirectUri, codeVerifier = '') {
    return this.request('/app/v1/auth/oidc/callback', {
      method: 'POST',
      json: { code, redirect_uri: redirectUri, code_verifier: codeVerifier },
    });
  }

  getMe() {
    return this.request('/app/v1/auth/me');
  }

  createUser(username, quotaBytes = 10737418240) {
    return this.request('/app/v1/auth/users', {
      method: 'POST',
      json: { username, quota_bytes: quotaBytes },
    });
  }

  // Album & Backup
  syncAlbums({ userId, groupId = 0, cursor = 0, excludeScreenshots = false }) {
    const q = new URLSearchParams({
      user_id: String(userId || 0),
      group_id: String(groupId || 0),
      cursor: String(cursor || 0),
      exclude_screenshots: String(Boolean(excludeScreenshots)),
    });
    return this.request(`/app/v1/albums/sync?${q.toString()}`);
  }

  findSimilarGroups(userId) {
    return this.request(`/app/v1/albums/similar-groups?user_id=${encodeURIComponent(userId)}`);
  }

  batchCheck(hashes) {
    return this.request('/app/v1/backup/batch-check', {
      method: 'POST',
      json: { hashes },
    });
  }

  uploadInit(region = '', replicas = 2) {
    return this.request('/app/v1/backup/upload-init', {
      method: 'POST',
      json: { region, replicas },
    });
  }

  async uploadRawObject(uploadPath, bytes, contentType = 'application/octet-stream') {
    const res = await fetch(`${this.baseUrl}${uploadPath}`, {
      method: 'PUT',
      headers: {
        ...(this.token ? { Authorization: `Bearer ${this.token}` } : {}),
        'Content-Type': contentType,
      },
      body: bytes,
    });
    if (!res.ok) {
      throw new Error(`Upload failed: HTTP ${res.status}`);
    }
    return res.json();
  }

  commitAsset(payload) {
    return this.request('/app/v1/backup/commit', {
      method: 'POST',
      json: payload,
    });
  }

  batchDelete(actorId, assetIds) {
    return this.request('/app/v1/assets/batch-delete', {
      method: 'POST',
      json: { actor_id: Number(actorId), asset_ids: assetIds },
    });
  }

  restoreAsset(assetId, actorId) {
    return this.request(`/app/v1/assets/${assetId}/restore`, {
      method: 'POST',
      json: { actor_id: Number(actorId) },
    });
  }

  mediaUrl(assetId, variant = 'thumb_sm') {
    return `${this.baseUrl}/media/v1/assets/${assetId}/${variant}`;
  }

  // Groups
  createGroup(creatorId, name) {
    return this.request('/app/v1/groups', {
      method: 'POST',
      json: { creator_id: Number(creatorId), name },
    });
  }

  addGroupMember(groupId, userId, role = 'MEMBER', canRestore = true) {
    return this.request(`/app/v1/groups/${groupId}/members`, {
      method: 'POST',
      json: { user_id: Number(userId), role, can_restore: Boolean(canRestore) },
    });
  }

  shareAssets(groupId, actorId, assetIds) {
    return this.request(`/app/v1/groups/${groupId}/shares`, {
      method: 'POST',
      json: { actor_id: Number(actorId), asset_ids: assetIds },
    });
  }

  // Cluster Admin
  listNodes() {
    return this.request('/api/v1/nodes');
  }

  createInvite(maxUses = 3, ttlMinutes = 60) {
    return this.request('/api/v1/nodes/invites', {
      method: 'POST',
      json: { max_uses: Number(maxUses), ttl_minutes: Number(ttlMinutes) },
    });
  }

  evaluateDecommission(nodeId) {
    return this.request(`/api/v1/nodes/${encodeURIComponent(nodeId)}/decommission/evaluate`, {
      method: 'POST',
    });
  }

  startDecommission(nodeId) {
    return this.request(`/api/v1/nodes/${encodeURIComponent(nodeId)}/decommission/start`, {
      method: 'POST',
    });
  }

  deleteNode(nodeId) {
    return this.request(`/api/v1/nodes/${encodeURIComponent(nodeId)}`, {
      method: 'DELETE',
    });
  }

  reconcileCluster(replicas = 2) {
    return this.request(`/api/v1/cluster/reconcile?replicas=${replicas}`, {
      method: 'POST',
    });
  }

  listObjects() {
    return this.request('/api/v1/objects');
  }

  // External Cloud Storage (OSS / S3)
  listExternalStorages() {
    return this.request('/api/v1/external-storages');
  }

  addExternalStorage(payload) {
    return this.request('/api/v1/external-storages', {
      method: 'POST',
      json: payload,
    });
  }

  probeExternalStorage(id) {
    return this.request(`/api/v1/external-storages/${id}/probe`, {
      method: 'POST',
    });
  }

  deleteExternalStorage(id) {
    return this.request(`/api/v1/external-storages/${id}`, {
      method: 'DELETE',
    });
  }

  updateExternalQuota(id, totalGb) {
    return this.request(`/api/v1/external-storages/${id}/quota`, {
      method: 'PUT',
      json: { total_gb: Number(totalGb) },
    });
  }

  listExternalObjects(id, prefix = '') {
    return this.request(`/api/v1/external-storages/${id}/objects?prefix=${encodeURIComponent(prefix)}`);
  }

  async uploadExternalObject(id, key, bytes, contentType = 'application/octet-stream') {
    const res = await fetch(`${this.baseUrl}/api/v1/external-storages/${id}/objects?key=${encodeURIComponent(key)}`, {
      method: 'POST',
      headers: {
        ...(this.token ? { Authorization: `Bearer ${this.token}` } : {}),
        'Content-Type': contentType,
      },
      body: bytes,
    });
    const data = await res.json();
    if (!res.ok) throw new Error(data?.error || `HTTP ${res.status}`);
    return data;
  }

  externalDownloadUrl(id, key) {
    return `${this.baseUrl}/api/v1/external-storages/${id}/objects/download?key=${encodeURIComponent(key)}`;
  }

  deleteExternalObject(id, key) {
    return this.request(`/api/v1/external-storages/${id}/objects?key=${encodeURIComponent(key)}`, {
      method: 'DELETE',
    });
  }

  getExternalPolicy(id) {
    return this.request(`/api/v1/external-storages/${id}/policy`);
  }

  saveExternalPolicy(id, policy) {
    return this.request(`/api/v1/external-storages/${id}/policy`, {
      method: 'PUT',
      json: policy,
    });
  }

  listDownloads() {
    return this.request('/api/v1/downloads');
  }

  downloadUrl(path) {
    return `${this.baseUrl}${path}`;
  }
}

export function formatBytes(bytes) {
  if (!bytes || bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let i = 0;
  let v = bytes;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i += 1;
  }
  return `${v.toFixed(2)} ${units[i]}`;
}
