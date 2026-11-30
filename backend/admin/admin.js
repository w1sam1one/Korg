/* Korgrundan admin – vanilla JS, inga byggsteg. */
(() => {
  'use strict';

  // Kartservern styrs av TILE_URL på servern (hämtas från /api/client-config).
  // OSM:s publika server har en användarpolicy: https://operations.osmfoundation.org/policies/tiles/
  const DEFAULT_TILE_URL = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
  const DEFAULT_CENTER = [57.7065, 11.967]; // Göteborg centrum
  const STATUS_LABEL = { ok: 'OK', snart_full: 'Snart full', full: 'Full' };

  const $ = (sel, root = document) => root.querySelector(sel);
  const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const fmt = (iso) => (iso ? new Date(iso).toLocaleString('sv-SE', { dateStyle: 'short', timeStyle: 'short' }) : '–');

  const state = {
    token: sessionStorage.getItem('kr_token'),
    me: null,
    areas: [],
    staff: [],
    bins: [],
    selectedId: null, // id för vald korg, 'new' för ny
    placing: false,
    dirtyPos: null,
  };

  // ------------------------------------------------------------------ API
  async function api(method, path, body, { raw = false } = {}) {
    const res = await fetch(path, {
      method,
      headers: {
        Accept: 'application/json',
        ...(body ? { 'Content-Type': 'application/json' } : {}),
        ...(state.token ? { Authorization: `Bearer ${state.token}` } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
    });
    if (res.status === 401 && path !== '/api/auth/login') {
      logout('Inloggningen har gått ut. Logga in igen.');
      throw new Error('401');
    }
    if (!res.ok) {
      let msg = `Fel ${res.status}`;
      try {
        const j = await res.json();
        if (typeof j.detail === 'string') msg = j.detail;
        else if (Array.isArray(j.detail)) msg = j.detail.map((d) => `${(d.loc || []).slice(-1)[0]}: ${d.msg}`).join(', ');
      } catch (_) { /* tomt */ }
      throw new Error(msg);
    }
    if (raw) return res;
    return res.status === 204 ? null : res.json();
  }

  let toastTimer;
  function toast(msg) {
    const el = $('#toast');
    el.textContent = msg;
    el.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { el.hidden = true; }, 3500);
  }
  const guard = (fn) => async (...args) => {
    try { await fn(...args); } catch (e) { if (e.message !== '401') toast(e.message); }
  };

  // ------------------------------------------------------------------ Inloggning
  $('#login-form').addEventListener('submit', async (ev) => {
    ev.preventDefault();
    const f = ev.target;
    $('#login-error').textContent = '';
    try {
      const r = await api('POST', '/api/auth/login', { username: f.username.value.trim(), password: f.password.value });
      if (r.staff.role !== 'admin') throw new Error('Kontot saknar admin-behörighet.');
      state.token = r.access_token;
      sessionStorage.setItem('kr_token', state.token);
      f.password.value = '';
      await start();
    } catch (e) {
      $('#login-error').textContent = e.message;
    }
  });

  function logout(msg) {
    state.token = null;
    sessionStorage.removeItem('kr_token');
    $('#app-view').hidden = true;
    $('#login-view').hidden = false;
    $('#login-error').textContent = msg || '';
  }
  $('#logout').addEventListener('click', () => logout());

  // ------------------------------------------------------------------ Flikar
  $$('.tabs button').forEach((btn) =>
    btn.addEventListener('click', () => {
      $$('.tabs button').forEach((b) => b.classList.toggle('active', b === btn));
      $$('.tab').forEach((t) => { t.hidden = t.id !== `tab-${btn.dataset.tab}`; });
      if (btn.dataset.tab === 'bins') setTimeout(() => map.invalidateSize(), 0);
      if (btn.dataset.tab === 'staff') loadStaff();
      if (btn.dataset.tab === 'log') loadLog();
      if (btn.dataset.tab === 'areas') renderAreas();
    })
  );

  // ------------------------------------------------------------------ Karta
  const map = L.map('map', { zoomControl: true }).setView(DEFAULT_CENTER, 15);
  fetch('/api/client-config')
    .then((r) => (r.ok ? r.json() : {}))
    .catch(() => ({}))
    .then((cfg) => {
      // OSM blockerar kartbilder utan Referer. Sidan i övrigt har no-referrer, så bara
      // kartbilderna får skicka ursprunget (t.ex. https://korgrundan.example.se), aldrig sökvägen.
      L.tileLayer(cfg.tile_url || DEFAULT_TILE_URL, {
        maxZoom: 19,
        attribution: '&copy; OpenStreetMap-bidragsgivare',
        referrerPolicy: 'strict-origin',
      }).addTo(map);
    });
  const markerLayer = L.layerGroup().addTo(map);
  const markers = new Map();

  function pinIcon(bin, selected) {
    const cls = ['pin', bin.status, selected ? 'selected' : '', selected && state.dirtyPos ? 'unsaved' : ''].join(' ');
    const size = selected ? 30 : 22;
    return L.divIcon({ className: '', html: `<div class="${cls}"></div>`, iconSize: [size, size], iconAnchor: [size / 2, size / 2] });
  }

  map.on('click', (ev) => {
    if (!state.placing) return;
    state.placing = false;
    $('#place-hint').hidden = true;
    const f = $('#bin-form');
    f.lat.value = ev.latlng.lat.toFixed(6);
    f.lng.value = ev.latlng.lng.toFixed(6);
    drawNewMarker(ev.latlng);
  });

  let newMarker = null;
  function drawNewMarker(latlng) {
    if (newMarker) newMarker.remove();
    newMarker = L.marker(latlng, { draggable: true, icon: pinIcon({ status: $('#bin-form').status.value }, true) }).addTo(map);
    newMarker.on('dragend', () => {
      const p = newMarker.getLatLng();
      $('#bin-form').lat.value = p.lat.toFixed(6);
      $('#bin-form').lng.value = p.lng.toFixed(6);
    });
  }

  function renderMap(fit) {
    markerLayer.clearLayers();
    markers.clear();
    for (const b of filteredBins()) {
      const selected = b.id === state.selectedId;
      const pos = selected && state.dirtyPos ? state.dirtyPos : [b.lat, b.lng];
      const m = L.marker(pos, { icon: pinIcon(b, selected), draggable: selected, title: b.name, zIndexOffset: selected ? 1000 : 0 });
      m.bindTooltip(esc(b.name));
      m.on('click', () => selectBin(b.id));
      if (selected) {
        m.on('dragend', () => {
          const p = m.getLatLng();
          state.dirtyPos = [p.lat, p.lng];
          const f = $('#bin-form');
          f.lat.value = p.lat.toFixed(6);
          f.lng.value = p.lng.toFixed(6);
          m.setIcon(pinIcon(b, true));
        });
      }
      m.addTo(markerLayer);
      markers.set(b.id, m);
    }
    if (fit) {
      const pts = filteredBins().map((b) => [b.lat, b.lng]);
      if (pts.length > 1) map.fitBounds(pts, { padding: [40, 40], maxZoom: 17 });
      else if (pts.length === 1) map.setView(pts[0], 17);
    }
  }

  // ------------------------------------------------------------------ Korgar
  function areaOptions(select, { all = false, none = true, noneLabel = '— Inget läge —' } = {}) {
    const cur = select.value;
    select.innerHTML =
      (all ? '<option value="all">Alla lägen</option>' : '') +
      (none ? `<option value="none">${esc(noneLabel)}</option>` : '') +
      state.areas.map((a) => `<option value="${a.id}">${esc(a.name)} (${a.bin_count})</option>`).join('');
    if ([...select.options].some((o) => o.value === cur)) select.value = cur;
  }

  function filteredBins() {
    const q = $('#bin-search').value.trim().toLowerCase();
    return state.bins.filter((b) => !q || b.name.toLowerCase().includes(q));
  }

  async function loadAreas() {
    state.areas = await api('GET', '/api/areas');
    areaOptions($('#bin-filter'), { all: true, noneLabel: 'Korgar utan läge' });
    areaOptions($('#bin-form').area_id);
    areaOptions($('#staff-form').default_area_id);
    areaOptions($('#log-filter').area_id, { all: true, none: false });
  }

  async function loadBins(fit = true) {
    const f = $('#bin-filter').value;
    const qs = f === 'all' ? '' : f === 'none' ? '?unassigned=true' : `?area_id=${encodeURIComponent(f)}`;
    state.bins = await api('GET', `/api/bins${qs}`);
    renderBinList();
    renderMap(fit);
  }

  function renderBinList() {
    const list = filteredBins();
    $('#bin-count').textContent = `${list.length} korgar`;
    $('#bin-list').innerHTML = list
      .map(
        (b) => `<li data-id="${b.id}" class="${b.id === state.selectedId ? 'selected' : ''}">
          <span class="dot ${b.status}" title="${STATUS_LABEL[b.status]}"></span>
          <span class="name">${esc(b.name)}</span>
          <span class="muted small">${esc(b.area_name || 'inget läge')}</span></li>`
      )
      .join('');
  }
  $('#bin-list').addEventListener('click', (ev) => {
    const li = ev.target.closest('li');
    if (li) selectBin(Number(li.dataset.id), true);
  });
  $('#bin-search').addEventListener('input', () => { renderBinList(); renderMap(false); });
  $('#bin-filter').addEventListener('change', guard(() => { closeForm(); return loadBins(true); }));

  function selectBin(id, pan = false) {
    const b = state.bins.find((x) => x.id === id);
    if (!b) return;
    if (newMarker) { newMarker.remove(); newMarker = null; }
    state.selectedId = id;
    state.dirtyPos = null;
    state.placing = false;
    const f = $('#bin-form');
    f.hidden = false;
    $('#place-hint').hidden = true;
    $('#bin-form-title').textContent = `Korg #${b.id}`;
    f.name.value = b.name;
    f.area_id.value = b.area_id == null ? 'none' : String(b.area_id);
    f.status.value = b.status;
    f.lock_method.value = b.lock_method;
    f.lat.value = b.lat;
    f.lng.value = b.lng;
    $('#bin-meta').textContent = b.last_emptied_at
      ? `Senast tömd ${fmt(b.last_emptied_at)} av ${b.last_emptied_by_name || 'okänd'}`
      : 'Ingen tömning registrerad';
    $('#bin-delete').hidden = false;
    renderBinList();
    renderMap(false);
    if (pan) map.setView([b.lat, b.lng], Math.max(map.getZoom(), 17));
  }

  function closeForm() {
    state.selectedId = null;
    state.dirtyPos = null;
    state.placing = false;
    if (newMarker) { newMarker.remove(); newMarker = null; }
    $('#bin-form').hidden = true;
    renderBinList();
    renderMap(false);
  }
  $('#bin-cancel').addEventListener('click', closeForm);

  $('#new-bin').addEventListener('click', () => {
    closeForm();
    const f = $('#bin-form');
    f.reset();
    state.selectedId = 'new';
    state.placing = true;
    f.hidden = false;
    $('#bin-form-title').textContent = 'Ny korg';
    $('#place-hint').hidden = false;
    $('#bin-meta').textContent = '';
    $('#bin-delete').hidden = true;
    const filt = $('#bin-filter').value;
    f.area_id.value = filt === 'all' ? 'none' : filt;
    f.lock_method.value = 'nyckel';
    f.name.focus();
  });

  // Ändrade koordinater i fälten flyttar markören direkt.
  ['lat', 'lng'].forEach((k) =>
    $('#bin-form')[k].addEventListener('change', () => {
      const f = $('#bin-form');
      const lat = parseFloat(f.lat.value), lng = parseFloat(f.lng.value);
      if (Number.isNaN(lat) || Number.isNaN(lng)) return;
      if (state.selectedId === 'new') drawNewMarker([lat, lng]);
      else { state.dirtyPos = [lat, lng]; renderMap(false); }
    })
  );

  $('#bin-form').addEventListener('submit', guard(async (ev) => {
    ev.preventDefault();
    const f = ev.target;
    const body = {
      name: f.name.value.trim(),
      area_id: f.area_id.value === 'none' ? null : Number(f.area_id.value),
      status: f.status.value,
      lock_method: f.lock_method.value.trim() || 'nyckel',
      lat: Number(f.lat.value),
      lng: Number(f.lng.value),
    };
    if (!f.lat.value || !f.lng.value) throw new Error('Klicka i kartan för att placera korgen.');
    const saved = state.selectedId === 'new'
      ? await api('POST', '/api/bins', body)
      : await api('PATCH', `/api/bins/${state.selectedId}`, body);
    toast(`Sparat: ${saved.name}`);
    if (newMarker) { newMarker.remove(); newMarker = null; }
    state.dirtyPos = null;
    await loadAreas();
    await loadBins(false);
    if (state.bins.some((b) => b.id === saved.id)) selectBin(saved.id);
    else closeForm();
  }));

  $('#bin-delete').addEventListener('click', guard(async () => {
    const b = state.bins.find((x) => x.id === state.selectedId);
    if (!b || !confirm(`Ta bort "${b.name}"?\n\nOm korgen har tömningshistorik arkiveras den i stället, så att loggen finns kvar.`)) return;
    const r = await api('DELETE', `/api/bins/${b.id}`);
    toast(r.archived ? 'Korgen arkiverades (historiken finns kvar).' : 'Korgen togs bort.');
    closeForm();
    await loadAreas();
    await loadBins(false);
  }));

  // ------------------------------------------------------------------ Lägen
  function renderAreas() {
    $('#area-rows').innerHTML = state.areas
      .map(
        (a) => `<tr data-id="${a.id}">
          <td><input value="${esc(a.name)}" maxlength="120" aria-label="Namn på läge"></td>
          <td>${a.bin_count}</td>
          <td class="actions"><button data-act="save">Spara namn</button> <button data-act="del" class="danger">Ta bort</button></td></tr>`
      )
      .join('');
  }
  $('#area-form').addEventListener('submit', guard(async (ev) => {
    ev.preventDefault();
    await api('POST', '/api/areas', { name: ev.target.name.value.trim() });
    ev.target.reset();
    await loadAreas();
    renderAreas();
    toast('Läget skapades.');
  }));
  $('#area-rows').addEventListener('click', guard(async (ev) => {
    const btn = ev.target.closest('button');
    if (!btn) return;
    const tr = btn.closest('tr');
    const id = tr.dataset.id;
    const area = state.areas.find((a) => String(a.id) === id);
    if (btn.dataset.act === 'save') {
      await api('PATCH', `/api/areas/${id}`, { name: $('input', tr).value.trim() });
      toast('Namnet sparades.');
    } else if (btn.dataset.act === 'del') {
      if (!confirm(`Ta bort läget "${area.name}"? Dess ${area.bin_count} korgar finns kvar men blir utan läge.`)) return;
      await api('DELETE', `/api/areas/${id}`);
      toast('Läget togs bort.');
    }
    await loadAreas();
    renderAreas();
    await loadBins(false);
  }));

  // ------------------------------------------------------------------ Personal
  async function loadStaff() {
    try {
      state.staff = await api('GET', '/api/staff');
    } catch (e) { if (e.message !== '401') toast(e.message); return; }
    const areaSel = (cur) =>
      `<select data-f="default_area_id"><option value="none">— Inget —</option>${state.areas
        .map((a) => `<option value="${a.id}" ${a.id === cur ? 'selected' : ''}>${esc(a.name)}</option>`)
        .join('')}</select>`;
    $('#staff-rows').innerHTML = state.staff
      .map(
        (s) => `<tr data-id="${s.id}">
          <td><input data-f="name" value="${esc(s.name)}"></td>
          <td>${esc(s.username)}</td>
          <td>${areaSel(s.default_area_id)}</td>
          <td><select data-f="role"><option value="staff" ${s.role === 'staff' ? 'selected' : ''}>Personal</option><option value="admin" ${s.role === 'admin' ? 'selected' : ''}>Admin</option></select></td>
          <td><input data-f="active" type="checkbox" ${s.active ? 'checked' : ''} aria-label="Aktiv"></td>
          <td><input data-f="password" type="password" minlength="8" placeholder="oförändrat" autocomplete="new-password"></td>
          <td class="actions"><button data-act="save">Spara</button></td></tr>`
      )
      .join('');
  }
  $('#staff-form').addEventListener('submit', guard(async (ev) => {
    ev.preventDefault();
    const f = ev.target;
    await api('POST', '/api/staff', {
      name: f.name.value.trim(),
      username: f.username.value.trim().toLowerCase(),
      password: f.password.value,
      role: f.role.value,
      default_area_id: f.default_area_id.value === 'none' ? null : Number(f.default_area_id.value),
    });
    f.reset();
    toast('Personen skapades.');
    await loadStaff();
  }));
  $('#staff-rows').addEventListener('click', guard(async (ev) => {
    const btn = ev.target.closest('button[data-act="save"]');
    if (!btn) return;
    const tr = btn.closest('tr');
    const get = (k) => $(`[data-f="${k}"]`, tr);
    const body = {
      name: get('name').value.trim(),
      role: get('role').value,
      active: get('active').checked,
      default_area_id: get('default_area_id').value === 'none' ? null : Number(get('default_area_id').value),
    };
    if (get('password').value) body.password = get('password').value;
    await api('PATCH', `/api/staff/${tr.dataset.id}`, body);
    toast(body.password ? 'Sparat. Personen loggas ut från sina enheter.' : 'Sparat.');
    await loadStaff();
  }));

  // ------------------------------------------------------------------ Logg
  function logQuery(format) {
    const f = $('#log-filter');
    const p = new URLSearchParams({ limit: '1000' });
    if (f.area_id.value !== 'all') p.set('area_id', f.area_id.value);
    if (f.staff_id.value !== 'all') p.set('staff_id', f.staff_id.value);
    if (f.since.value) p.set('since', new Date(`${f.since.value}T00:00:00`).toISOString());
    if (f.until.value) {
      const d = new Date(`${f.until.value}T00:00:00`);
      d.setDate(d.getDate() + 1);
      p.set('until', d.toISOString());
    }
    if (format) p.set('format', format);
    return `/api/emptyings?${p}`;
  }
  async function loadLog() {
    const sel = $('#log-filter').staff_id;
    if (!state.staff.length) { try { state.staff = await api('GET', '/api/staff'); } catch (_) { /* ignoreras */ } }
    const cur = sel.value || 'all';
    sel.innerHTML = '<option value="all">Alla</option>' + state.staff.map((s) => `<option value="${s.id}">${esc(s.name)}</option>`).join('');
    sel.value = cur;
    const rows = await api('GET', logQuery());
    $('#log-rows').innerHTML = rows.length
      ? rows
          .map(
            (e) => `<tr><td>${fmt(e.emptied_at)}</td><td>${esc(e.bin_name)}</td><td>${esc(e.area_name || '–')}</td>
              <td>${esc(e.staff_name || '–')}</td><td class="muted">${fmt(e.received_at)}</td></tr>`
          )
          .join('')
      : '<tr><td colspan="5" class="muted">Inga tömningar för valt filter.</td></tr>';
  }
  $('#log-filter').addEventListener('submit', guard(async (ev) => { ev.preventDefault(); await loadLog(); }));
  $('#log-csv').addEventListener('click', guard(async () => {
    const res = await api('GET', logQuery('csv'), null, { raw: true });
    const url = URL.createObjectURL(await res.blob());
    const a = Object.assign(document.createElement('a'), { href: url, download: 'tomningslogg.csv' });
    document.body.append(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }));

  // ------------------------------------------------------------------ Start
  async function start() {
    try {
      state.me = await api('GET', '/api/me');
    } catch (_) { if (state.token) logout(); return; }
    if (state.me.role !== 'admin') { logout('Kontot saknar admin-behörighet.'); return; }
    $('#who').textContent = state.me.name;
    $('#login-view').hidden = true;
    $('#app-view').hidden = false;
    setTimeout(() => map.invalidateSize(), 0);
    await guard(async () => { await loadAreas(); await loadBins(true); })();
  }

  if (state.token) start();
  else logout();
})();
