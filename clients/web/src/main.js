import { MeshImageClient, formatBytes } from './api.js';

const PROVIDER_LABELS = {
  ALIYUN_OSS: '阿里云 OSS',
  AWS_S3: 'AWS S3',
  MINIO: 'MinIO 对象存储',
  CLOUDFLARE_R2: 'Cloudflare R2',
};

const baseUrlInput = document.getElementById('baseUrlInput');
const userIdInput = document.getElementById('userIdInput');
const usernameInput = document.getElementById('usernameInput');
const authStatus = document.getElementById('authStatus');

const savedBase = localStorage.getItem('meshimage_base_url');
if (savedBase) baseUrlInput.value = savedBase;
const client = new MeshImageClient(baseUrlInput.value, localStorage.getItem('meshimage_jwt') || '');
if (client.token) {
  authStatus.textContent = '已认证';
  authStatus.className = 'badge ok';
}

let activeProvider = 'ALIYUN_OSS';
let activeStorageId = null;
let allStorages = [];
const selectedAssets = new Set();
const selectedNodes = new Set();
const selectedCloudFiles = new Set();
let lastNodeIds = [];
let lastCloudKeys = [];
let lastGalleryIds = [];

function syncBaseUrl() {
  client.baseUrl = baseUrlInput.value.replace(/\/$/, '');
  localStorage.setItem('meshimage_base_url', client.baseUrl);
}
baseUrlInput.addEventListener('change', syncBaseUrl);

function closeMobileMenu() {
  document.getElementById('sidebar')?.classList.remove('open');
  document.getElementById('sidebarBackdrop')?.classList.remove('open');
}
document.getElementById('menuToggleBtn')?.addEventListener('click', () => {
  document.getElementById('sidebar')?.classList.toggle('open');
  document.getElementById('sidebarBackdrop')?.classList.toggle('open');
});
document.getElementById('sidebarBackdrop')?.addEventListener('click', closeMobileMenu);

function switchNav(target) {
  closeMobileMenu();
  document.querySelectorAll('.nav-item').forEach((n) => n.classList.toggle('active', n.dataset.nav === target));
  document.querySelectorAll('.panel').forEach((p) => p.classList.remove('active'));

  if (target.startsWith('provider:')) {
    activeProvider = target.split(':')[1];
    document.getElementById('panel-cloud').classList.add('active');
    document.getElementById('cloudTitle').textContent = `${PROVIDER_LABELS[activeProvider] || activeProvider} 管理控制台`;
    document.getElementById('addCloudHeading').textContent = `接入 ${PROVIDER_LABELS[activeProvider] || activeProvider}`;
    loadCloudProviderView();
    return;
  }

  document.getElementById(`panel-${target}`).classList.add('active');
  if (target === 'overview') loadOverview();
  if (target === 'nodes') loadNodes();
  if (target === 'objects') loadObjects();
  if (target === 'downloads') loadDownloads();
}

document.querySelectorAll('.nav-item').forEach((btn) => {
  btn.addEventListener('click', () => switchNav(btn.dataset.nav));
});
document.querySelectorAll('.quick-nav').forEach((btn) => {
  btn.addEventListener('click', () => switchNav(btn.dataset.target));
});

// Cloud subtabs
document.querySelectorAll('.subtab').forEach((btn) => {
  btn.addEventListener('click', () => {
    document.querySelectorAll('.subtab').forEach((b) => b.classList.remove('active'));
    document.querySelectorAll('.subpanel').forEach((p) => p.classList.remove('active'));
    btn.classList.add('active');
    document.getElementById(`subpanel-${btn.dataset.subtab}`).classList.add('active');
    if (btn.dataset.subtab === 'cloud-files' && activeStorageId) loadCloudFiles();
  });
});

// Login
document.getElementById('loginBtn').addEventListener('click', async () => {
  syncBaseUrl();
  try {
    const uid = Number(userIdInput.value || 1);
    const username = usernameInput.value.trim() || 'admin';
    try { await client.createUser(username, 50 * 1024 * 1024 * 1024); } catch {}
    const res = await client.login(uid, username, 'web-console');
    client.setToken(res.token);
    localStorage.setItem('meshimage_jwt', res.token);
    authStatus.textContent = `${username} (#${uid})`;
    authStatus.className = 'badge ok';
  } catch (err) {
    authStatus.textContent = `失败: ${err.message}`;
    authStatus.className = 'badge danger';
  }
});

function sha256FallbackBytes(bytes) {
  const K = [0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2];
  const H = [0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19];
  const l = bytes.length, bitLen = l * 8;
  const padded = new Uint8Array(((l + 9 + 63) >> 6) << 6);
  padded.set(bytes); padded[l] = 0x80;
  const dv = new DataView(padded.buffer);
  dv.setUint32(padded.length - 4, bitLen >>> 0, false);
  dv.setUint32(padded.length - 8, Math.floor(bitLen / 0x100000000), false);
  const w = new Int32Array(64), r = (x,n) => (x>>>n)|(x<<(32-n));
  for (let i = 0; i < padded.length; i += 64) {
    for (let j = 0; j < 16; j++) w[j] = dv.getInt32(i + j * 4, false);
    for (let j = 16; j < 64; j++) {
      const s0 = r(w[j-15],7)^r(w[j-15],18)^(w[j-15]>>>3), s1 = r(w[j-2],17)^r(w[j-2],19)^(w[j-2]>>>10);
      w[j] = (w[j-16] + s0 + w[j-7] + s1) | 0;
    }
    let [a,b,c,d,e,f,g,h] = H;
    for (let j = 0; j < 64; j++) {
      const S1 = r(e,6)^r(e,11)^r(e,25), ch = (e&f)^(~e&g), t1 = (h+S1+ch+K[j]+w[j])|0;
      const S0 = r(a,2)^r(a,13)^r(a,22), maj = (a&b)^(a&c)^(b&c), t2 = (S0+maj)|0;
      h=g; g=f; f=e; e=(d+t1)|0; d=c; c=b; b=a; a=(t1+t2)|0;
    }
    H[0]=(H[0]+a)|0; H[1]=(H[1]+b)|0; H[2]=(H[2]+c)|0; H[3]=(H[3]+d)|0;
    H[4]=(H[4]+e)|0; H[5]=(H[5]+f)|0; H[6]=(H[6]+g)|0; H[7]=(H[7]+h)|0;
  }
  const out = new Uint8Array(32), od = new DataView(out.buffer);
  H.forEach((v, idx) => od.setUint32(idx * 4, v, false));
  return out;
}

async function sha256Digest(bytes) {
  if (window.crypto?.subtle) {
    return new Uint8Array(await window.crypto.subtle.digest('SHA-256', bytes));
  }
  return sha256FallbackBytes(bytes);
}

// Logto OIDC PKCE Login & Callback
async function startLogtoLogin() {
  syncBaseUrl();
  try {
    const cfg = await client.getOIDCConfig();
    if (!cfg.enabled) {
      authStatus.textContent = '服务端未配置 Logto OIDC';
      authStatus.className = 'badge warn';
      return;
    }
    const array = new Uint8Array(32);
    crypto.getRandomValues(array);
    const verifier = btoa(String.fromCharCode(...array)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
    const digest = await sha256Digest(new TextEncoder().encode(verifier));
    const challenge = btoa(String.fromCharCode(...digest)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
    sessionStorage.setItem('logto_pkce_verifier', verifier);
    const redirectUri = window.location.origin + window.location.pathname;
    const params = new URLSearchParams({
      client_id: cfg.app_id,
      redirect_uri: redirectUri,
      response_type: 'code',
      scope: 'openid profile email',
      code_challenge: challenge,
      code_challenge_method: 'S256',
    });
    window.location.href = `${cfg.endpoint}/oidc/auth?${params.toString()}`;
  } catch (err) {
    authStatus.textContent = `OIDC 失败: ${err.message}`;
    authStatus.className = 'badge danger';
  }
}

document.getElementById('logtoLoginBtn')?.addEventListener('click', startLogtoLogin);

(async function handleOIDCCallback() {
  const q = new URLSearchParams(window.location.search);
  const code = q.get('code');
  if (!code) return;
  try {
    const verifier = sessionStorage.getItem('logto_pkce_verifier') || '';
    const redirectUri = window.location.origin + window.location.pathname;
    const res = await client.exchangeOIDCCode(code, redirectUri, verifier);
    client.setToken(res.token);
    localStorage.setItem('meshimage_jwt', res.token);
    if (res.user?.id) userIdInput.value = res.user.id;
    if (res.user?.username) usernameInput.value = res.user.username;
    authStatus.textContent = `Logto: ${res.user?.username || 'OIDC'} (#${res.user?.id || ''})`;
    authStatus.className = 'badge ok';
    window.history.replaceState({}, document.title, window.location.pathname);
  } catch (err) {
    authStatus.textContent = `OIDC 回调失败: ${err.message}`;
    authStatus.className = 'badge danger';
  }
})();

// 1. Overview
async function loadOverview() {
  syncBaseUrl();
  try {
    const [nRes, oRes, eRes] = await Promise.all([
      client.listNodes(),
      client.listObjects(),
      client.listExternalStorages(),
    ]);
    const nodes = nRes.nodes || [];
    const activeNodes = nodes.filter((n) => (n.status ?? n.Status) === 'ACTIVE').length;
    const totalBytes = nodes.reduce((s, n) => s + (n.total_bytes ?? n.TotalBytes ?? 0), 0);
    const usedBytes = nodes.reduce((s, n) => s + (n.used_bytes ?? n.UsedBytes ?? 0), 0);
    const objects = oRes.objects || oRes || [];
    const storages = eRes.storages || [];

    document.getElementById('kpiNodes').textContent = `${activeNodes} / ${nodes.length}`;
    document.getElementById('kpiCapacity').textContent = `${formatBytes(usedBytes)} / ${formatBytes(totalBytes)}`;
    document.getElementById('kpiExternal').textContent = String(storages.length);
    document.getElementById('kpiObjects').textContent = String(objects.length);

    const tbody = document.getElementById('overviewExternalBody');
    tbody.innerHTML = storages.length === 0
      ? '<tr><td colspan="5">暂无外部云存储</td></tr>'
      : storages.map((s) => {
        const pct = s.total_bytes > 0 ? Math.min(100, (s.used_bytes / s.total_bytes) * 100) : 0;
        return `
        <tr>
          <td>${s.name}</td>
          <td>${s.provider}</td>
          <td><code>${s.bucket}</code></td>
          <td>${formatBytes(s.used_bytes)} / ${formatBytes(s.total_bytes)} (${pct.toFixed(1)}%)</td>
          <td><span class="badge ${s.node_status === 'ACTIVE' ? 'ok' : 'danger'}">${s.node_status}</span></td>
        </tr>`;
      }).join('');
  } catch (err) {
    document.getElementById('kpiNodes').textContent = '连接失败';
  }
}
document.getElementById('refreshOverviewBtn').addEventListener('click', loadOverview);

// 2. Nodes
function updateNodeSelectUI() {
  const allSel = lastNodeIds.length > 0 && lastNodeIds.every((id) => selectedNodes.has(id));
  const btn = document.getElementById('selectAllNodesBtn');
  if (btn) btn.textContent = allSel ? '取消全选' : '全选节点';
  const cnt = document.getElementById('nodeSelCount');
  if (cnt) cnt.textContent = String(selectedNodes.size);
}
async function loadNodes() {
  syncBaseUrl();
  const grid = document.getElementById('nodesGrid');
  const evalBox = document.getElementById('evalBox');
  const res = await client.listNodes();
  const nodes = res.nodes || [];
  lastNodeIds = nodes.map((n) => n.id ?? n.ID);
  selectedNodes.clear();
  updateNodeSelectUI();
  grid.innerHTML = '';
  for (const n of nodes) {
    const id = n.id ?? n.ID;
    const role = n.role ?? n.Role ?? 'STORAGE_ONLY';
    const region = n.region ?? n.Region ?? '-';
    const state = n.status ?? n.Status ?? 'ACTIVE';
    const total = n.total_bytes ?? n.TotalBytes ?? 0;
    const used = n.used_bytes ?? n.UsedBytes ?? 0;
    const pct = total > 0 ? Math.min(100, (used / total) * 100) : 0;
    const card = document.createElement('div');
    card.className = 'node-card';
    card.innerHTML = `
      <div style="display:flex;justify-content:space-between;align-items:center">
        <label style="display:flex;align-items:center;gap:6px;cursor:pointer">
          <input type="checkbox" class="node-chk" data-id="${id}" />
          <strong>${id}</strong>
        </label>
        <span class="badge ${state === 'ACTIVE' ? 'ok' : 'danger'}">${state}</span>
      </div>
      <div class="status-line">${role} | ${region}</div>
      <div class="progress-bar"><div class="progress-fill ${pct >= 85 ? 'high' : ''}" style="width:${pct.toFixed(1)}%"></div></div>
      <div class="status-line">${formatBytes(used)} / ${formatBytes(total)} (${pct.toFixed(1)}%)</div>
      <div class="form-row" style="margin:0">
        <button class="btn eval-btn" data-id="${id}">下线评估</button>
        <button class="btn danger decomm-btn" data-id="${id}">迁移下线</button>
      </div>
    `;
    grid.appendChild(card);
  }
  grid.querySelectorAll('.node-chk').forEach((chk) => {
    chk.addEventListener('change', () => {
      if (chk.checked) selectedNodes.add(chk.dataset.id);
      else selectedNodes.delete(chk.dataset.id);
      updateNodeSelectUI();
    });
  });
  grid.querySelectorAll('.eval-btn').forEach((b) => {
    b.addEventListener('click', async () => {
      const out = await client.evaluateDecommission(b.dataset.id);
      evalBox.classList.remove('hidden');
      evalBox.innerHTML = `<h3>${b.dataset.id} 下线评估</h3><pre class="code-box">${JSON.stringify(out, null, 2)}</pre>`;
    });
  });
  grid.querySelectorAll('.decomm-btn').forEach((b) => {
    b.addEventListener('click', async () => {
      await client.startDecommission(b.dataset.id);
      await loadNodes();
    });
  });
}
document.getElementById('selectAllNodesBtn')?.addEventListener('click', () => {
  const allSel = lastNodeIds.length > 0 && lastNodeIds.every((id) => selectedNodes.has(id));
  if (allSel) selectedNodes.clear();
  else lastNodeIds.forEach((id) => selectedNodes.add(id));
  document.querySelectorAll('.node-chk').forEach((c) => { c.checked = selectedNodes.has(c.dataset.id); });
  updateNodeSelectUI();
});
document.getElementById('batchDecommNodesBtn')?.addEventListener('click', async () => {
  if (!selectedNodes.size) return;
  for (const nid of selectedNodes) {
    await client.startDecommission(nid);
  }
  await loadNodes();
});
document.getElementById('refreshNodesBtn').addEventListener('click', loadNodes);
document.getElementById('reconcileBtn').addEventListener('click', async () => {
  const out = await client.reconcileCluster(2);
  const evalBox = document.getElementById('evalBox');
  evalBox.classList.remove('hidden');
  evalBox.innerHTML = `<h3>副本巡检结果</h3><pre class="code-box">${JSON.stringify(out, null, 2)}</pre>`;
});
document.getElementById('createInviteBtn').addEventListener('click', async () => {
  const out = await client.createInvite(Number(document.getElementById('inviteUsesInput').value || 3));
  const box = document.getElementById('inviteBox');
  box.classList.remove('hidden');
  box.innerHTML = `<h3>节点邀请链接</h3><pre class="code-box">${JSON.stringify(out, null, 2)}</pre>`;
});

// 3. External Cloud Console (OSS / S3 / MinIO / R2)
document.getElementById('toggleAddCloudBtn').addEventListener('click', () => {
  document.getElementById('addCloudCard').classList.toggle('hidden');
});

async function loadCloudProviderView() {
  syncBaseUrl();
  const res = await client.listExternalStorages();
  allStorages = (res.storages || []).filter((s) => s.provider === activeProvider);
  const select = document.getElementById('cloudInstanceSelect');
  select.innerHTML = allStorages.map((s) => `<option value="${s.id}">${s.name} (${s.bucket})</option>`).join('');

  if (allStorages.length === 0) {
    activeStorageId = null;
    document.getElementById('cloudEmptyNotice').classList.remove('hidden');
    document.getElementById('cloudConsoleBody').classList.add('hidden');
    return;
  }
  document.getElementById('cloudEmptyNotice').classList.add('hidden');
  document.getElementById('cloudConsoleBody').classList.remove('hidden');
  activeStorageId = Number(select.value || allStorages[0].id);
  await renderSelectedCloudStorage();
}

document.getElementById('cloudInstanceSelect').addEventListener('change', async (e) => {
  activeStorageId = Number(e.target.value);
  await renderSelectedCloudStorage();
});
document.getElementById('refreshCloudBtn').addEventListener('click', loadCloudProviderView);

async function renderSelectedCloudStorage() {
  const s = allStorages.find((x) => x.id === activeStorageId);
  if (!s) return;
  document.getElementById('coBucket').textContent = s.bucket;
  document.getElementById('coProvider').textContent = `${s.provider} | 节点: ${s.node_id}`;
  document.getElementById('coStatus').innerHTML = `<span class="badge ${s.node_status === 'ACTIVE' ? 'ok' : 'danger'}">${s.node_status}</span>`;
  document.getElementById('coEndpoint').textContent = s.endpoint;
  document.getElementById('coRegion').textContent = `Region: ${s.region} | Key: ${s.access_key_id}`;
  const pct = s.total_bytes > 0 ? Math.min(100, (s.used_bytes / s.total_bytes) * 100) : 0;
  const fill = document.getElementById('coQuotaFill');
  fill.style.width = `${pct.toFixed(1)}%`;
  fill.className = `progress-fill ${pct >= 85 ? 'high' : ''}`;
  document.getElementById('coQuotaText').textContent = `已用 ${formatBytes(s.used_bytes)} / 上限 ${formatBytes(s.total_bytes)} (${pct.toFixed(1)}%，超限将拒绝写入)`;
  document.getElementById('coQuotaGbInput').value = s.total_bytes > 0 ? (s.total_bytes / (1024 * 1024 * 1024)).toFixed(2) : '1024';

  const pol = await client.getExternalPolicy(s.id);
  document.getElementById('coAclBadge').textContent = `ACL: ${pol.acl}`;
  document.getElementById('coTlsBadge').textContent = `TLS: ${pol.min_tls_version} | HTTPS: ${pol.force_https ? '强制' : '可选'}`;

  document.getElementById('aclSelect').value = pol.acl || 'private';
  document.getElementById('blockPublicCheckbox').checked = Boolean(pol.block_public_access);
  document.getElementById('bucketPolicyInput').value = pol.bucket_policy_json || '{}';

  document.getElementById('allowEmptyReferer').checked = Boolean(pol.allow_empty_referer);
  document.getElementById('refererWhitelistInput').value = (pol.referer_whitelist || []).join('\n');
  document.getElementById('refererBlacklistInput').value = (pol.referer_blacklist || []).join('\n');
  document.getElementById('corsOriginsInput').value = pol.cors_allowed_origins || '*';
  document.getElementById('corsMethodsInput').value = pol.cors_allowed_methods || 'GET,HEAD';
  document.getElementById('corsHeadersInput').value = pol.cors_allowed_headers || '*';
  document.getElementById('corsMaxAgeInput').value = pol.cors_max_age_seconds ?? 600;
  document.getElementById('tlsVersionSelect').value = pol.min_tls_version || 'TLSv1.2';
  document.getElementById('forceHttpsCheckbox').checked = Boolean(pol.force_https);
}

document.getElementById('addStorageBtn').addEventListener('click', async () => {
  const statusEl = document.getElementById('extStorageStatus');
  try {
    const out = await client.addExternalStorage({
      name: document.getElementById('extNameInput').value.trim(),
      provider: activeProvider,
      endpoint: document.getElementById('extEndpointInput').value.trim(),
      region: document.getElementById('extRegionInput').value.trim(),
      bucket: document.getElementById('extBucketInput').value.trim(),
      prefix: document.getElementById('extPrefixInput').value.trim(),
      total_gb: Number(document.getElementById('extTotalGbInput').value || 1024),
      access_key_id: document.getElementById('extAkInput').value.trim(),
      secret_access_key: document.getElementById('extSkInput').value,
    });
    statusEl.textContent = `接入成功：${out.node_id} (${out.node_status})`;
    document.getElementById('addCloudCard').classList.add('hidden');
    await loadCloudProviderView();
  } catch (err) {
    statusEl.textContent = `接入失败: ${err.message}`;
  }
});

document.getElementById('saveQuotaBtn').addEventListener('click', async () => {
  if (!activeStorageId) return;
  const gb = Number(document.getElementById('coQuotaGbInput').value || 0);
  if (gb <= 0) return;
  await client.updateExternalQuota(activeStorageId, gb);
  document.getElementById('coProbeResult').textContent = `已更新存储上限为 ${gb} GB`;
  await loadCloudProviderView();
});

document.getElementById('probeCloudBtn').addEventListener('click', async () => {
  if (!activeStorageId) return;
  const out = await client.probeExternalStorage(activeStorageId);
  document.getElementById('coLatency').textContent = `延迟: ${out.health?.LatencyMs ?? 0}ms`;
  document.getElementById('coProbeResult').textContent = out.error
    ? `探测失败: ${out.error}`
    : `探测正常: Healthy=${out.health?.Healthy}, Latency=${out.health?.LatencyMs}ms`;
  await loadCloudProviderView();
});

document.getElementById('deleteCloudBtn').addEventListener('click', async () => {
  if (!activeStorageId) return;
  await client.deleteExternalStorage(activeStorageId);
  await loadCloudProviderView();
});

function updateCloudFilesSelectUI() {
  const allSel = lastCloudKeys.length > 0 && lastCloudKeys.every((k) => selectedCloudFiles.has(k));
  const chk = document.getElementById('cloudFilesSelectAllChk');
  if (chk) chk.checked = allSel;
  const btn = document.getElementById('selectAllCloudFilesBtn');
  if (btn) btn.textContent = allSel ? '取消全选' : '全选';
  const cnt = document.getElementById('cloudFileSelCount');
  if (cnt) cnt.textContent = String(selectedCloudFiles.size);
}
async function loadCloudFiles() {
  if (!activeStorageId) return;
  const prefix = document.getElementById('filePrefixInput').value.trim();
  const tbody = document.getElementById('cloudFilesBody');
  const statusEl = document.getElementById('cloudFilesStatus');
  try {
    const res = await client.listExternalObjects(activeStorageId, prefix);
    const list = res.objects || [];
    lastCloudKeys = list.map((o) => o.key);
    selectedCloudFiles.clear();
    updateCloudFilesSelectUI();
    statusEl.textContent = `共 ${list.length} 个文件`;
    tbody.innerHTML = list.length === 0
      ? '<tr><td colspan="6">当前前缀下暂无文件</td></tr>'
      : list.map((o) => `
        <tr>
          <td><input type="checkbox" class="cloud-file-chk" data-key="${o.key}" /></td>
          <td><code>${o.key}</code></td>
          <td>${formatBytes(o.size_bytes)}</td>
          <td>${o.storage_class || 'STANDARD'}</td>
          <td>${o.last_modified ? String(o.last_modified).slice(0, 19).replace('T', ' ') : '-'}</td>
          <td>
            <a class="btn" href="${client.externalDownloadUrl(activeStorageId, o.key)}" target="_blank">下载</a>
            <button class="btn danger del-file-btn" data-key="${o.key}">删除</button>
          </td>
        </tr>
      `).join('');
    tbody.querySelectorAll('.cloud-file-chk').forEach((c) => {
      c.addEventListener('change', () => {
        if (c.checked) selectedCloudFiles.add(c.dataset.key);
        else selectedCloudFiles.delete(c.dataset.key);
        updateCloudFilesSelectUI();
      });
    });
    tbody.querySelectorAll('.del-file-btn').forEach((b) => {
      b.addEventListener('click', async () => {
        await client.deleteExternalObject(activeStorageId, b.dataset.key);
        await loadCloudFiles();
      });
    });
  } catch (err) {
    statusEl.textContent = `列表查询失败: ${err.message}`;
  }
}
function toggleAllCloudFiles(forceState) {
  const allSel = typeof forceState === 'boolean' ? !forceState : (lastCloudKeys.length > 0 && lastCloudKeys.every((k) => selectedCloudFiles.has(k)));
  if (allSel) selectedCloudFiles.clear();
  else lastCloudKeys.forEach((k) => selectedCloudFiles.add(k));
  document.querySelectorAll('.cloud-file-chk').forEach((c) => { c.checked = selectedCloudFiles.has(c.dataset.key); });
  updateCloudFilesSelectUI();
}
document.getElementById('cloudFilesSelectAllChk')?.addEventListener('change', (e) => toggleAllCloudFiles(e.target.checked));
document.getElementById('selectAllCloudFilesBtn')?.addEventListener('click', () => toggleAllCloudFiles());
document.getElementById('batchDeleteCloudFilesBtn')?.addEventListener('click', async () => {
  if (!activeStorageId || !selectedCloudFiles.size) return;
  for (const k of selectedCloudFiles) {
    await client.deleteExternalObject(activeStorageId, k);
  }
  await loadCloudFiles();
});

document.getElementById('listFilesBtn').addEventListener('click', loadCloudFiles);
document.getElementById('cloudUploadBtn').addEventListener('click', async () => {
  if (!activeStorageId) return;
  const f = document.getElementById('cloudUploadInput').files?.[0];
  const statusEl = document.getElementById('cloudFilesStatus');
  if (!f) { statusEl.textContent = '请先选择文件'; return; }
  if (f.size > 10 * 1024 * 1024) { statusEl.textContent = '单次控制台直传限制 <= 10MB'; return; }
  const buf = await f.arrayBuffer();
  await client.uploadExternalObject(activeStorageId, f.name, buf, f.type || 'application/octet-stream');
  statusEl.textContent = `上传成功: ${f.name}`;
  await loadCloudFiles();
});

async function savePolicy(statusTargetId) {
  if (!activeStorageId) return;
  const el = document.getElementById(statusTargetId);
  const splitLines = (id) => document.getElementById(id).value.split('\n').map((s) => s.trim()).filter(Boolean);
  try {
    const res = await client.saveExternalPolicy(activeStorageId, {
      acl: document.getElementById('aclSelect').value,
      block_public_access: document.getElementById('blockPublicCheckbox').checked,
      bucket_policy_json: document.getElementById('bucketPolicyInput').value.trim() || '{}',
      allow_empty_referer: document.getElementById('allowEmptyReferer').checked,
      referer_whitelist: splitLines('refererWhitelistInput'),
      referer_blacklist: splitLines('refererBlacklistInput'),
      cors_allowed_origins: document.getElementById('corsOriginsInput').value.trim(),
      cors_allowed_methods: document.getElementById('corsMethodsInput').value.trim(),
      cors_allowed_headers: document.getElementById('corsHeadersInput').value.trim(),
      cors_max_age_seconds: Number(document.getElementById('corsMaxAgeInput').value || 600),
      min_tls_version: document.getElementById('tlsVersionSelect').value,
      force_https: document.getElementById('forceHttpsCheckbox').checked,
    });
    const warn = (res.sync_warnings || []).join('; ');
    el.textContent = warn ? `已保存本地策略（云端同步提示: ${warn}）` : '策略已保存并同步生效';
    await renderSelectedCloudStorage();
  } catch (err) {
    el.textContent = `保存失败: ${err.message}`;
  }
}

document.getElementById('saveAclBtn').addEventListener('click', () => savePolicy('aclStatus'));
document.getElementById('saveSecurityBtn').addEventListener('click', () => savePolicy('securityStatus'));

// 4. Objects
async function loadObjects() {
  const tbody = document.getElementById('objectsTableBody');
  const res = await client.listObjects();
  const list = res.objects || res || [];
  tbody.innerHTML = list.map((o) => `
    <tr>
      <td><code>${(o.hash ?? o.Hash ?? '').slice(0, 16)}...</code></td>
      <td>${formatBytes(o.size_bytes ?? o.SizeBytes ?? 0)}</td>
      <td>${o.replicas ?? o.Replicas ?? 0}</td>
      <td>${(o.nodes ?? o.Nodes ?? []).join(', ')}</td>
      <td>${o.storage_tier ?? o.StorageTier ?? 'STANDARD'}</td>
    </tr>
  `).join('');
}
document.getElementById('refreshObjectsBtn').addEventListener('click', loadObjects);

// 5. Gallery & 6. Groups
async function sha256Hex(buffer) {
  const digest = await crypto.subtle.digest('SHA-256', buffer);
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, '0')).join('');
}
function updateGallerySelectUI() {
  const allSel = lastGalleryIds.length > 0 && lastGalleryIds.every((id) => selectedAssets.has(id));
  const btn = document.getElementById('selectAllGalleryBtn');
  if (btn) btn.textContent = allSel ? '取消全选' : '全选';
  const cnt = document.getElementById('gallerySelCount');
  if (cnt) cnt.textContent = String(selectedAssets.size);
}
async function syncGallery() {
  const res = await client.syncAlbums({
    userId: Number(userIdInput.value || 1),
    excludeScreenshots: document.getElementById('excludeScreenshots').checked,
  });
  const list = res.assets || [];
  document.getElementById('galleryStatus').textContent = `共 ${list.length} 个资产`;
  const grid = document.getElementById('galleryGrid');
  selectedAssets.clear();
  lastGalleryIds = list.map((a) => Number(a.id ?? a.ID));
  updateGallerySelectUI();
  grid.innerHTML = list.map((a) => {
    const id = a.id ?? a.ID;
    const name = a.original_filename ?? a.OriginalFilename;
    const tier = a.storage_tier ?? a.StorageTier ?? 'STANDARD';
    return `<div class="asset-card" data-id="${id}">
      <div style="position:relative">
        <img class="asset-thumb" src="${client.mediaUrl(id, 'thumb_sm')}" />
        <input type="checkbox" class="gallery-chk" data-id="${id}" style="position:absolute;top:8px;right:8px;width:18px;height:18px;cursor:pointer" />
      </div>
      <div class="asset-body"><div><strong>${name}</strong></div><div><span class="badge">${tier}</span></div></div>
    </div>`;
  }).join('');
  grid.querySelectorAll('.gallery-chk').forEach((chk) => {
    chk.addEventListener('change', () => {
      const aid = Number(chk.dataset.id);
      if (chk.checked) selectedAssets.add(aid);
      else selectedAssets.delete(aid);
      updateGallerySelectUI();
    });
  });
}
document.getElementById('selectAllGalleryBtn')?.addEventListener('click', () => {
  const allSel = lastGalleryIds.length > 0 && lastGalleryIds.every((id) => selectedAssets.has(id));
  if (allSel) selectedAssets.clear();
  else lastGalleryIds.forEach((id) => selectedAssets.add(id));
  document.querySelectorAll('.gallery-chk').forEach((chk) => { chk.checked = selectedAssets.has(Number(chk.dataset.id)); });
  updateGallerySelectUI();
});
document.getElementById('batchDeleteBtn')?.addEventListener('click', async () => {
  if (!selectedAssets.size) return;
  await client.batchDelete(Number(userIdInput.value || 1), Array.from(selectedAssets));
  await syncGallery();
});
document.getElementById('syncAlbumBtn').addEventListener('click', syncGallery);
document.getElementById('similarBtn').addEventListener('click', async () => {
  const res = await client.findSimilarGroups(Number(userIdInput.value || 1));
  const p = document.getElementById('similarPanel');
  p.classList.remove('hidden');
  p.innerHTML = `<pre class="code-box">${JSON.stringify(res.groups || [], null, 2)}</pre>`;
});
document.getElementById('uploadBtn').addEventListener('click', async () => {
  const files = Array.from(document.getElementById('uploadFileInput').files || []);
  if (!files.length) return;
  const init = await client.uploadInit('', 2);
  for (const f of files) {
    const buf = await f.arrayBuffer();
    const hash = await sha256Hex(buf);
    await client.uploadRawObject(init.upload_path, buf, f.type || 'application/octet-stream');
    await client.commitAsset({ owner_id: Number(userIdInput.value || 1), original_filename: f.name, media_type: 'photo', primary_object_hash: hash, size_bytes: f.size });
  }
  await syncGallery();
});

document.getElementById('createGroupBtn').addEventListener('click', async () => {
  const res = await client.createGroup(Number(userIdInput.value || 1), document.getElementById('groupNameInput').value);
  document.getElementById('groupResult').textContent = JSON.stringify(res, null, 2);
});
document.getElementById('addMemberBtn').addEventListener('click', async () => {
  const res = await client.addGroupMember(Number(document.getElementById('memberGroupIdInput').value), Number(document.getElementById('memberUserIdInput').value), document.getElementById('memberRoleSelect').value, document.getElementById('canRestoreCheckbox').checked);
  document.getElementById('groupResult').textContent = JSON.stringify(res, null, 2);
});
document.getElementById('shareAssetsBtn').addEventListener('click', async () => {
  const ids = document.getElementById('shareAssetIdsInput').value.split(',').map((s) => Number(s.trim())).filter(Boolean);
  const res = await client.shareAssets(Number(document.getElementById('shareGroupIdInput').value), Number(userIdInput.value || 1), ids);
  document.getElementById('groupResult').textContent = JSON.stringify(res, null, 2);
});
document.getElementById('loadGroupAlbumBtn').addEventListener('click', async () => {
  const res = await client.syncAlbums({ userId: Number(userIdInput.value || 1), groupId: Number(document.getElementById('viewGroupIdInput').value || 0) });
  document.getElementById('groupResult').textContent = JSON.stringify(res, null, 2);
});

async function loadDownloads() {
  syncBaseUrl();
  const tbody = document.getElementById('downloadsTableBody');
  try {
    const res = await client.listDownloads();
    const list = res.artifacts || [];
    tbody.innerHTML = list.map((a) => `
      <tr>
        <td><strong>${a.name}</strong></td>
        <td>${a.platform}</td>
        <td><code>${a.version || '-'}</code></td>
        <td>${a.build_time || '-'}</td>
        <td><code>${a.filename}</code></td>
        <td>${a.available && a.size_bytes ? formatBytes(a.size_bytes) : '-'}</td>
        <td><span class="badge ${a.available ? 'ok' : 'warn'}">${a.available ? '已发布' : '未构建'}</span></td>
        <td>${a.available
          ? `<a class="btn accent" href="${a.download_url.startsWith('http') ? a.download_url : client.downloadUrl(a.download_url)}" target="_blank" rel="noopener">${a.id === 'android-apk' ? 'GitHub Release 下载' : '下载安装包'}</a>${a.release_url ? ` <a class="btn" href="${a.release_url}" target="_blank" rel="noopener">Release 页面</a>` : ''}`
          : `<span class="status-line">${a.build_hint}</span>`}</td>
      </tr>
    `).join('');
  } catch (err) {
    tbody.innerHTML = `<tr><td colspan="8">加载失败: ${err.message}</td></tr>`;
  }
}
document.getElementById('refreshDownloadsBtn').addEventListener('click', loadDownloads);

loadOverview();
