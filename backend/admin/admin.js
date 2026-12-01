/* Korgrundan admin – vanilla JS, inga byggsteg. */
(() => {
  'use strict';

  // Kartservern styrs av TILE_URL på servern (hämtas från /api/client-config).
  // OSM:s publika server har en användarpolicy: https://operations.osmfoundation.org/policies/tiles/
  const DEFAULT_TILE_URL = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
  const DEFAULT_CENTER = [57.7065, 11.967]; // Göteborg centrum
  const STATUS_LABEL = { ok: 'OK', snart_full: 'Snart full', full: 'Full' };
  const KIND_LABEL = { plocka: 'Plocka skräp', blasa: 'Blås till sopmaskin' };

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
      if (btn.dataset.tab === 'plan') { setTimeout(() => planMap.invalidateSize(), 0); guard(loadPlan)(); }
    })
  );

  // ------------------------------------------------------------------ Karta
  const map = L.map('map', { zoomControl: true }).setView(DEFAULT_CENTER, 15);
  const planMap = L.map('plan-map', { zoomControl: true }).setView(DEFAULT_CENTER, 15);
  fetch('/api/client-config')
    .then((r) => (r.ok ? r.json() : {}))
    .catch(() => ({}))
    .then((cfg) => {
      // OSM blockerar kartbilder utan Referer. Sidan i övrigt har no-referrer, så bara
      // kartbilderna får skicka ursprunget (t.ex. https://korgrundan.example.se), aldrig sökvägen.
      for (const m of [map, planMap]) {
        L.tileLayer(cfg.tile_url || DEFAULT_TILE_URL, {
          maxZoom: 19,
          attribution: '&copy; OpenStreetMap-bidragsgivare',
          referrerPolicy: 'strict-origin',
        }).addTo(m);
      }
    });
  const markerLayer = L.layerGroup().addTo(map);
  const markers = new Map();

  // Papperskorgssymbolen som visar en korg på kartorna (samma som i appen).
  const BIN_SVG = '<svg class="bin-svg" viewBox="0 0 24 24" aria-hidden="true"><path d="M6 19c0 1.1.9 2 2 2h8c1.1 0 2-.9 2-2V7H6v12zM19 4h-3.5l-1-1h-5l-1 1H5v2h14V4z"/></svg>';

  function pinIcon(bin, selected) {
    const cls = ['pin', bin.status, selected ? 'selected' : '', selected && state.dirtyPos ? 'unsaved' : ''].join(' ');
    const size = selected ? 40 : 32;
    return L.divIcon({ className: '', html: `<div class="${cls}">${BIN_SVG}</div>`, iconSize: [size, size], iconAnchor: [size / 2, size / 2] });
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
  function areaOptions(select, { all = false, none = true, noneLabel = '— Inget leg —' } = {}) {
    const cur = select.value;
    select.innerHTML =
      (all ? '<option value="all">Alla leg</option>' : '') +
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
    areaOptions($('#bin-filter'), { all: true, noneLabel: 'Korgar utan leg' });
    areaOptions($('#bin-form').area_id);
    areaOptions($('#staff-form').default_area_id);
    areaOptions($('#log-filter').area_id, { all: true, none: false });
    areaOptions($('#plan-area'), { none: false });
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
          <span class="muted small">${esc(b.area_name || 'inget leg')}</span></li>`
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

  // ------------------------------------------------------------------ Leg
  function renderAreas() {
    $('#area-rows').innerHTML = state.areas
      .map(
        (a) => `<tr data-id="${a.id}">
          <td><input value="${esc(a.name)}" maxlength="120" aria-label="Namn på leg"></td>
          <td>${a.bin_count}</td>
          <td>${a.bin_order && a.bin_order.length ? 'Ja' : 'Nej'}</td>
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
    toast('Leget skapades.');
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
      if (!confirm(`Ta bort leget "${area.name}"? Dess ${area.bin_count} korgar och dess ytor finns kvar men blir utan leg.`)) return;
      await api('DELETE', `/api/areas/${id}`);
      toast('Leget togs bort.');
    }
    await loadAreas();
    renderAreas();
    await loadBins(false);
  }));

  // ------------------------------------------------------------------ Ordning och ytor
  // Admin bestämmer tömningsordningen i ett leg och ritar ytor där personalen plockar
  // eller blåser skräp. Servern kontrollerar att bara admin får spara (require_admin).
  const plan = {
    areaId: null,
    bins: [], // korgar i leget
    order: [], // korg-id i den ordning admin ser just nu (osparad)
    savedOrder: [],
    tasks: [],
    taskId: null, // vald yta: id, 'new' eller null
    points: [], // [[lat, lng], ...] för ytan som redigeras
  };
  const planLayer = L.layerGroup().addTo(planMap);

  function numberIcon(n, selected) {
    const label = n == null ? '–' : String(n);
    return L.divIcon({
      className: '',
      html: `<div class="num-pin${selected ? ' selected' : ''}">${BIN_SVG}<span class="num-badge">${esc(label)}</span></div>`,
      iconSize: [34, 34],
      iconAnchor: [17, 17],
    });
  }
  const vertexIcon = L.divIcon({ className: '', html: '<div class="vertex"></div>', iconSize: [16, 16], iconAnchor: [8, 8] });

  // Olika streckmönster per uppgiftstyp, så att typen inte bara syns som färg.
  function taskStyle(t, selected) {
    const blasa = t.kind === 'blasa';
    return {
      color: blasa ? '#6a1b9a' : '#00695c',
      weight: selected ? 5 : 3,
      dashArray: blasa ? '10 6' : null,
      fillOpacity: selected ? 0.35 : 0.2,
    };
  }

  async function loadPlan() {
    const sel = $('#plan-area');
    if (!sel.value && state.areas.length) sel.value = String(state.areas[0].id);
    const id = Number(sel.value);
    if (!id) { renderPlan(); return; }
    const changed = id !== plan.areaId;
    plan.areaId = id;
    const [bins, tasks] = await Promise.all([api('GET', `/api/areas/${id}/bins`), api('GET', `/api/tasks?area_id=${id}`)]);
    plan.bins = bins;
    plan.savedOrder = bins.filter((b) => b.sort_order != null).map((b) => b.id);
    // Korgar utan plats läggs sist (i namnordning, som servern skickar dem).
    plan.order = bins.map((b) => b.id);
    plan.tasks = tasks;
    if (changed) closeTaskForm(false);
    renderPlan(changed);
  }
  $('#plan-area').addEventListener('change', guard(loadPlan));

  function orderDirty() {
    return plan.order.join(',') !== plan.bins.map((b) => b.id).join(',') || plan.savedOrder.length !== plan.bins.length;
  }

  function renderPlan(fit = false) {
    const byId = new Map(plan.bins.map((b) => [b.id, b]));
    $('#order-list').innerHTML = plan.order
      .map((id, i) => {
        const b = byId.get(id);
        return `<li data-id="${id}">
          <span class="num">${i + 1}</span>
          <span class="name">${esc(b.name)}</span>
          <button type="button" data-act="up" aria-label="Flytta upp ${esc(b.name)}" ${i === 0 ? 'disabled' : ''}>▲</button>
          <button type="button" data-act="down" aria-label="Flytta ner ${esc(b.name)}" ${i === plan.order.length - 1 ? 'disabled' : ''}>▼</button></li>`;
      })
      .join('') || '<li class="muted">Inga korgar i det här leget.</li>';
    $('#order-status').textContent = !plan.bins.length
      ? ''
      : plan.savedOrder.length === 0
        ? 'Ingen ordning sparad än. Personalen ser korgarna i namnordning.'
        : orderDirty()
          ? 'Du har ändrat ordningen. Glöm inte att spara.'
          : 'Ordningen är sparad.';

    $('#task-list').innerHTML = plan.tasks.length
      ? plan.tasks
          .map(
            (t) => `<li data-id="${t.id}" class="${t.id === plan.taskId ? 'selected' : ''}">
              <span class="kind ${t.kind}">${esc(KIND_LABEL[t.kind])}</span>
              <span class="name">${esc(t.name)}</span></li>`
          )
          .join('')
      : '<li class="muted">Inga ytor i det här leget.</li>';

    planLayer.clearLayers();
    plan.order.forEach((id, i) => {
      const b = byId.get(id);
      L.marker([b.lat, b.lng], { icon: numberIcon(i + 1), title: b.name }).bindTooltip(`${i + 1}. ${esc(b.name)}`).addTo(planLayer);
    });
    for (const t of plan.tasks) {
      if (t.id === plan.taskId) continue; // den som redigeras ritas nedan
      L.polygon(t.polygon, taskStyle(t, false))
        .bindTooltip(`${esc(KIND_LABEL[t.kind])}: ${esc(t.name)}`)
        .on('click', () => selectTask(t.id))
        .addTo(planLayer);
    }
    if (plan.taskId != null) {
      const kind = $('#task-form').kind.value;
      if (plan.points.length >= 2) L.polygon(plan.points, taskStyle({ kind }, true)).addTo(planLayer);
      plan.points.forEach((p, i) => {
        const m = L.marker(p, { icon: vertexIcon, draggable: true, title: `Hörn ${i + 1}` }).addTo(planLayer);
        m.on('dragend', () => {
          const ll = m.getLatLng();
          plan.points[i] = [ll.lat, ll.lng];
          renderPlan();
        });
      });
      $('#task-points').textContent = `${plan.points.length} hörn ritade${plan.points.length < 3 ? ' (minst 3 behövs)' : ''}.`;
    }
    if (fit) {
      const pts = [...plan.bins.map((b) => [b.lat, b.lng]), ...plan.tasks.flatMap((t) => t.polygon)];
      if (pts.length > 1) planMap.fitBounds(pts, { padding: [40, 40], maxZoom: 17 });
      else if (pts.length === 1) planMap.setView(pts[0], 17);
    }
  }

  $('#order-list').addEventListener('click', (ev) => {
    const btn = ev.target.closest('button[data-act]');
    if (!btn) return;
    const id = Number(btn.closest('li').dataset.id);
    const i = plan.order.indexOf(id);
    const j = btn.dataset.act === 'up' ? i - 1 : i + 1;
    if (j < 0 || j >= plan.order.length) return;
    [plan.order[i], plan.order[j]] = [plan.order[j], plan.order[i]];
    renderPlan();
    // Behåll fokus på samma knapp, så att man kan trycka flera gånger i rad med tangentbordet.
    const again = $(`#order-list li[data-id="${id}"] button[data-act="${btn.dataset.act}"]`);
    if (again && !again.disabled) again.focus();
  });
  $('#order-save').addEventListener('click', guard(async () => {
    if (!plan.areaId) return;
    await api('PUT', `/api/areas/${plan.areaId}/order`, { bin_ids: plan.order });
    toast('Ordningen sparades. Personalen ser den vid nästa uppdatering.');
    await loadAreas();
    await loadPlan();
  }));
  $('#order-reset').addEventListener('click', guard(loadPlan));
  $('#order-clear').addEventListener('click', guard(async () => {
    if (!plan.areaId || !confirm('Ta bort tömningsordningen i det här leget? Personalen ser då korgarna i namnordning.')) return;
    await api('PUT', `/api/areas/${plan.areaId}/order`, { bin_ids: [] });
    toast('Ordningen togs bort.');
    await loadAreas();
    await loadPlan();
  }));

  // Ytor
  $('#task-list').addEventListener('click', (ev) => {
    const li = ev.target.closest('li[data-id]');
    if (li) selectTask(Number(li.dataset.id), true);
  });

  function selectTask(id, pan = false) {
    const t = plan.tasks.find((x) => x.id === id);
    if (!t) return;
    plan.taskId = id;
    plan.points = t.polygon.map((p) => [...p]);
    const f = $('#task-form');
    f.hidden = false;
    $('#task-form-title').textContent = 'Ändra yta';
    f.kind.value = t.kind;
    f.name.value = t.name;
    f.note.value = t.note;
    f.sort_order.value = t.sort_order ?? '';
    $('#task-meta').textContent = t.last_done_at
      ? `Senast klar ${fmt(t.last_done_at)} av ${t.last_done_by_name || 'okänd'}`
      : 'Inte utförd än';
    $('#task-delete').hidden = false;
    renderPlan();
    if (pan) planMap.fitBounds(t.polygon, { padding: [60, 60], maxZoom: 18 });
  }

  function closeTaskForm(render = true) {
    plan.taskId = null;
    plan.points = [];
    $('#task-form').hidden = true;
    if (render) renderPlan();
  }
  $('#task-cancel').addEventListener('click', () => closeTaskForm());

  $('#new-task').addEventListener('click', () => {
    if (!plan.areaId) { toast('Skapa ett leg först.'); return; }
    const f = $('#task-form');
    f.reset();
    plan.taskId = 'new';
    plan.points = [];
    f.hidden = false;
    $('#task-form-title').textContent = 'Ny yta';
    $('#task-meta').textContent = '';
    $('#task-delete').hidden = true;
    renderPlan();
    f.name.focus();
  });
  $('#task-form').kind.addEventListener('change', () => renderPlan());

  planMap.on('click', (ev) => {
    if (plan.taskId == null) return;
    if (plan.points.length >= 200) { toast('En yta kan ha högst 200 hörn.'); return; }
    plan.points.push([Number(ev.latlng.lat.toFixed(6)), Number(ev.latlng.lng.toFixed(6))]);
    renderPlan();
  });
  $('#task-undo-point').addEventListener('click', () => { plan.points.pop(); renderPlan(); });
  $('#task-clear-points').addEventListener('click', () => { plan.points = []; renderPlan(); });

  $('#task-form').addEventListener('submit', guard(async (ev) => {
    ev.preventDefault();
    const f = ev.target;
    if (plan.points.length < 3) throw new Error('Rita ytan: klicka minst 3 hörn i kartan.');
    const body = {
      kind: f.kind.value,
      name: f.name.value.trim(),
      note: f.note.value.trim(),
      sort_order: f.sort_order.value ? Number(f.sort_order.value) : null,
      polygon: plan.points,
    };
    const saved = plan.taskId === 'new'
      ? await api('POST', '/api/tasks', { ...body, area_id: plan.areaId })
      : await api('PATCH', `/api/tasks/${plan.taskId}`, body);
    toast(`Sparat: ${saved.name}`);
    await loadPlan();
    selectTask(saved.id);
  }));

  $('#task-delete').addEventListener('click', guard(async () => {
    const t = plan.tasks.find((x) => x.id === plan.taskId);
    if (!t || !confirm(`Ta bort ytan "${t.name}"?\n\nHar den utförda uppgifter i loggen arkiveras den i stället, så att loggen finns kvar.`)) return;
    const r = await api('DELETE', `/api/tasks/${t.id}`);
    toast(r.archived ? 'Ytan arkiverades (historiken finns kvar).' : 'Ytan togs bort.');
    closeTaskForm(false);
    await loadPlan();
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
  function logQuery(format, path = '/api/emptyings') {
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
    return `${path}?${p}`;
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
    const done = await api('GET', logQuery(null, '/api/task-completions'));
    $('#task-log-rows').innerHTML = done.length
      ? done
          .map(
            (c) => `<tr><td>${fmt(c.done_at)}</td><td>${esc(KIND_LABEL[c.task_kind] || c.task_kind)}</td><td>${esc(c.task_name)}</td>
              <td>${esc(c.area_name || '–')}</td><td>${esc(c.staff_name || '–')}</td><td class="muted">${fmt(c.received_at)}</td></tr>`
          )
          .join('')
      : '<tr><td colspan="6" class="muted">Inga utförda uppgifter för valt filter.</td></tr>';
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
