/* Korgrundan admin – vanilla JS, inga byggsteg. */
(() => {
  'use strict';

  // Kartservern styrs av TILE_URL på servern (hämtas från /api/client-config).
  // OSM:s publika server har en användarpolicy: https://operations.osmfoundation.org/policies/tiles/
  const DEFAULT_TILE_URL = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
  const DEFAULT_CENTER = [57.7065, 11.967]; // Göteborg centrum
  const STATUS_LABEL = { ok: 'OK', snart_full: 'Snart full', full: 'Full' };
  const KIND_LABEL = { plocka: 'Plocka skräp', blasa: 'Blås till sopmaskin' };
  const SEV_LABEL = { hog: 'Hög', medel: 'Medel', lag: 'Låg' };
  const ISSUE_POLL_MS = 30000;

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
    mode: null, // null | 'bin' | 'binPlaced' | 'plocka' | 'blasa' | 'editTask' | 'issue' | 'issuePlaced'
    issuePos: null, // [lat, lng] för nytt ärende
    tasks: [],
    taskId: null, // vald yta: id, 'new' eller null
    points: [], // [[lat, lng], ...] för ytan som redigeras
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
    clearInterval(issueTimer);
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
      if (btn.dataset.tab === 'issues') { setTimeout(() => issueMap.invalidateSize(), 0); guard(() => loadIssues(true))(); }
    })
  );

  // ------------------------------------------------------------------ Karta
  const map = L.map('map', { zoomControl: true }).setView(DEFAULT_CENTER, 15);
  const planMap = L.map('plan-map', { zoomControl: true }).setView(DEFAULT_CENTER, 15);
  const issueMap = L.map('issue-map', { zoomControl: true }).setView(DEFAULT_CENTER, 15);
  fetch('/api/client-config')
    .then((r) => (r.ok ? r.json() : {}))
    .catch(() => ({}))
    .then((cfg) => {
      // OSM blockerar kartbilder utan Referer. Sidan i övrigt har no-referrer, så bara
      // kartbilderna får skicka ursprunget (t.ex. https://korgrundan.example.se), aldrig sökvägen.
      for (const m of [map, planMap, issueMap]) {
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

  function renderMap(fit) {
    markerLayer.clearLayers();
    markers.clear();
    for (const b of filteredBins()) {
      const selected = b.id === state.selectedId;
      const pos = selected && state.dirtyPos ? state.dirtyPos : [b.lat, b.lng];
      const m = L.marker(pos, { icon: pinIcon(b, selected), draggable: selected, title: b.name, zIndexOffset: selected ? 1000 : 0 });
      m.bindTooltip(esc(b.name));
      m.on('click', () => { if (!state.mode || state.mode === 'binPlaced') selectBin(b.id); });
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
    renderTasks();
    if (fit) {
      const pts = [...filteredBins().map((b) => [b.lat, b.lng]), ...filteredTasks().flatMap((t) => t.polygon)];
      if (pts.length > 1) map.fitBounds(pts, { padding: [40, 40], maxZoom: 17 });
      else if (pts.length === 1) map.setView(pts[0], 17);
    }
  }

  // ------------------------------------------------------------------ Korgar och ytor (fliken Karta)
  // Admin väljer FÖRST vad som ska läggas till (korg, plocka skräp eller blås till sopmaskin)
  // och klickar sedan i kartan. Utan ett valt läge gör ett klick i kartan ingenting, så att
  // man inte kan råka lägga fel sak. Servern kontrollerar att bara admin får spara (require_admin).
  const MODE_TEXT = {
    bin: 'Ny korg: klicka i kartan där korgen står. Du kan dra den efteråt.',
    binPlaced: 'Ny korg: dra den om det behövs, skriv namnet till vänster och tryck Spara korg.',
    plocka: 'Ny yta, PLOCKA SKRÄP: klicka ut ytans hörn i kartan (minst 3). Skriv sedan namnet och tryck Spara yta.',
    blasa: 'Ny yta, BLÅS TILL SOPMASKIN: klicka ut ytans hörn i kartan (minst 3). Skriv sedan namnet och tryck Spara yta.',
    editTask: 'Ändra yta: klicka i kartan för att lägga till hörn, dra ett hörn för att flytta det.',
    issue: 'Nytt ärende: klicka i kartan där ärendet är. Du kan dra pricken efteråt.',
    issuePlaced: 'Nytt ärende: dra pricken om det behövs, välj nivå, skriv en kort beskrivning och tryck Skicka ärende.',
  };
  const taskLayer = L.layerGroup().addTo(map);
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

  function areaOptions(select, { all = false, none = true, noneLabel = '— Inget leg —' } = {}) {
    const cur = select.value;
    select.innerHTML =
      (all ? '<option value="all">Alla leg</option>' : '') +
      (none ? `<option value="none">${esc(noneLabel)}</option>` : '') +
      state.areas.map((a) => `<option value="${a.id}">${esc(a.name)} (${a.bin_count})</option>`).join('');
    if ([...select.options].some((o) => o.value === cur)) select.value = cur;
  }

  const search = () => $('#bin-search').value.trim().toLowerCase();
  function filteredBins() {
    const q = search();
    return state.bins.filter((b) => !q || b.name.toLowerCase().includes(q));
  }
  function filteredTasks() {
    const q = search();
    return state.tasks.filter((t) => !q || t.name.toLowerCase().includes(q));
  }

  async function loadAreas() {
    state.areas = await api('GET', '/api/areas');
    areaOptions($('#bin-filter'), { all: true, noneLabel: 'Korgar utan leg' });
    areaOptions($('#bin-form').area_id);
    areaOptions($('#task-form').area_id, { none: false });
    areaOptions($('#staff-form').default_area_id);
    areaOptions($('#log-filter').area_id, { all: true, none: false });
    areaOptions($('#plan-area'), { none: false });
    areaOptions($('#issue-form').area_id, { none: false });
    areaOptions($('#issue-area'), { all: true, none: false });
  }

  async function loadBins(fit = true) {
    const f = $('#bin-filter').value;
    const qs = f === 'all' ? '' : f === 'none' ? '?unassigned=true' : `?area_id=${encodeURIComponent(f)}`;
    const [bins, tasks] = await Promise.all([
      api('GET', `/api/bins${qs}`),
      // Ytor hör alltid till ett leg, så "Korgar utan leg" har inga.
      f === 'none' ? [] : api('GET', `/api/tasks${f === 'all' ? '' : `?area_id=${encodeURIComponent(f)}`}`),
    ]);
    state.bins = bins;
    state.tasks = tasks;
    renderBinList();
    renderMap(fit);
    if (issues.open.length) renderIssueMaps(false); // öppna ärenden i det leg som visas
  }

  function renderBinList() {
    const list = filteredBins();
    $('#bin-count').textContent = `(${list.length})`;
    $('#bin-list').innerHTML = list.length
      ? list
          .map(
            (b) => `<li data-id="${b.id}" class="${b.id === state.selectedId ? 'selected' : ''}">
          <span class="dot ${b.status}" title="${STATUS_LABEL[b.status]}"></span>
          <span class="name">${esc(b.name)}</span>
          <span class="muted small">${esc(b.area_name || 'inget leg')}</span></li>`
          )
          .join('')
      : '<li class="muted">Inga korgar här.</li>';
    const tasks = filteredTasks();
    $('#task-count').textContent = `(${tasks.length})`;
    $('#task-list').innerHTML = tasks.length
      ? tasks
          .map(
            (t) => `<li data-id="${t.id}" class="${t.id === state.taskId ? 'selected' : ''}">
              <span class="kind ${t.kind}">${esc(KIND_LABEL[t.kind])}</span>
              <span class="name">${esc(t.name)}</span></li>`
          )
          .join('')
      : '<li class="muted">Inga ytor här.</li>';
  }
  $('#bin-list').addEventListener('click', (ev) => {
    const li = ev.target.closest('li[data-id]');
    if (li) selectBin(Number(li.dataset.id), true);
  });
  $('#task-list').addEventListener('click', (ev) => {
    const li = ev.target.closest('li[data-id]');
    if (li) selectTask(Number(li.dataset.id), true);
  });
  $('#bin-search').addEventListener('input', () => { renderBinList(); renderMap(false); });
  $('#bin-filter').addEventListener('change', guard(() => { closeAll(); return loadBins(true); }));

  // ---- Läge: vad gör ett klick i kartan just nu?
  function setMode(mode) {
    state.mode = mode;
    $$('.add-btn').forEach((b) => {
      const on = b.dataset.mode === mode || (mode === 'binPlaced' && b.dataset.mode === 'bin') || (mode === 'issuePlaced' && b.dataset.mode === 'issue');
      b.classList.toggle('active', on);
      b.setAttribute('aria-pressed', on ? 'true' : 'false');
    });
    $('#mode-banner').hidden = !mode;
    $('#mode-text').textContent = mode ? MODE_TEXT[mode] : '';
    $('#mode-undo').hidden = !(mode === 'plocka' || mode === 'blasa' || mode === 'editTask');
    $('#map').classList.toggle('placing', ['bin', 'plocka', 'blasa', 'editTask', 'issue'].includes(mode));
  }

  map.on('click', (ev) => {
    const lat = Number(ev.latlng.lat.toFixed(6)), lng = Number(ev.latlng.lng.toFixed(6));
    if (state.mode === 'bin') {
      const f = $('#bin-form');
      f.lat.value = lat;
      f.lng.value = lng;
      drawNewMarker([lat, lng]);
      setMode('binPlaced');
      f.name.focus();
    } else if (state.mode === 'issue' || state.mode === 'issuePlaced') {
      placeIssue([lat, lng]);
      setMode('issuePlaced');
      $('#issue-form').description.focus();
    } else if (state.mode === 'plocka' || state.mode === 'blasa' || state.mode === 'editTask') {
      if (state.points.length >= 200) { toast('En yta kan ha högst 200 hörn.'); return; }
      state.points.push([lat, lng]);
      renderMap(false);
    }
    // Inget läge valt: klicket gör ingenting.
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

  function renderTasks() {
    taskLayer.clearLayers();
    for (const t of filteredTasks()) {
      if (t.id === state.taskId) continue; // den som redigeras ritas nedan
      L.polygon(t.polygon, taskStyle(t, false))
        .bindTooltip(`${esc(KIND_LABEL[t.kind])}: ${esc(t.name)}`)
        .on('click', (ev) => {
          // Under ritning räknas klicket som ett nytt hörn (klicket bubblar vidare till kartan),
          // inte som att välja en annan yta.
          if (state.mode) return;
          // Annars väljs ytan, och klicket får inte nå kartan (då blev det ett hörn för mycket).
          L.DomEvent.stopPropagation(ev);
          selectTask(t.id);
        })
        .addTo(taskLayer);
    }
    if (state.taskId == null) return;
    const kind = $('#task-form').kind.value;
    if (state.points.length >= 2) L.polygon(state.points, { ...taskStyle({ kind }, true), interactive: false }).addTo(taskLayer);
    state.points.forEach((p, i) => {
      const m = L.marker(p, { icon: vertexIcon, draggable: true, title: `Hörn ${i + 1}` }).addTo(taskLayer);
      m.on('dragend', () => {
        const ll = m.getLatLng();
        state.points[i] = [Number(ll.lat.toFixed(6)), Number(ll.lng.toFixed(6))];
        renderMap(false);
      });
    });
    const n = state.points.length;
    $('#task-points').textContent = n < 3 ? `${n} hörn klickade. Minst 3 behövs.` : `${n} hörn klickade. Ytan är klar att spara.`;
  }

  function closeAll() {
    state.selectedId = null;
    state.dirtyPos = null;
    state.taskId = null;
    state.points = [];
    if (newMarker) { newMarker.remove(); newMarker = null; }
    if (newIssueMarker) { newIssueMarker.remove(); newIssueMarker = null; }
    state.issuePos = null;
    $('#bin-form').hidden = true;
    $('#task-form').hidden = true;
    $('#issue-form').hidden = true;
    setMode(null);
    renderBinList();
    renderMap(false);
  }
  $('#bin-cancel').addEventListener('click', closeAll);
  $('#task-cancel').addEventListener('click', closeAll);
  $('#issue-cancel').addEventListener('click', closeAll);
  $('#mode-cancel').addEventListener('click', closeAll);
  $('#mode-undo').addEventListener('click', () => { state.points.pop(); renderMap(false); });
  document.addEventListener('keydown', (ev) => { if (ev.key === 'Escape' && state.mode) closeAll(); });

  // Den leg som nya saker hamnar i: det som visas, annars inget (korg) eller det första (yta).
  function currentLeg() {
    const f = $('#bin-filter').value;
    return f === 'all' || f === 'none' ? null : f;
  }

  $$('.add-btn').forEach((btn) =>
    btn.addEventListener('click', () => {
      const mode = btn.dataset.mode;
      closeAll();
      if (mode === 'bin') {
        const f = $('#bin-form');
        f.reset();
        state.selectedId = 'new';
        f.hidden = false;
        $('#bin-form-title').textContent = 'Ny korg';
        $('#bin-meta').textContent = '';
        $('#bin-delete').hidden = true;
        f.area_id.value = currentLeg() || 'none';
        f.lock_method.value = 'nyckel';
      } else if (mode === 'issue') {
        if (!state.areas.length) { toast('Skapa ett leg först (fliken Leg).'); return; }
        const f = $('#issue-form');
        f.reset();
        f.hidden = false;
        f.area_id.value = currentLeg() || String(state.areas[0].id);
        $('#issue-pos').textContent = 'Klicka i kartan där ärendet är.';
        guard(showRecipients)();
      } else {
        if (!state.areas.length) { toast('Skapa ett leg först (fliken Leg).'); return; }
        const f = $('#task-form');
        f.reset();
        state.taskId = 'new';
        state.points = [];
        f.hidden = false;
        f.kind.value = mode;
        f.area_id.value = currentLeg() || String(state.areas[0].id);
        $('#task-form-title').textContent = 'Ny yta';
        $('#task-kind-label').textContent = KIND_LABEL[mode];
        $('#task-kind-label').className = `kind-big ${mode}`;
        $('#task-meta').textContent = '';
        $('#task-delete').hidden = true;
      }
      setMode(mode);
      renderMap(false);
    })
  );

  function selectBin(id, pan = false) {
    const b = state.bins.find((x) => x.id === id);
    if (!b) return;
    closeAll();
    state.selectedId = id;
    const f = $('#bin-form');
    f.hidden = false;
    $('#bin-form-title').textContent = `Korg #${b.id}`;
    f.name.value = b.name;
    f.area_id.value = b.area_id == null ? 'none' : String(b.area_id);
    f.status.value = b.status;
    f.lock_method.value = b.lock_method;
    f.lat.value = b.lat;
    f.lng.value = b.lng;
    $('#bin-meta').textContent =
      (b.last_emptied_at ? `Senast tömd ${fmt(b.last_emptied_at)} av ${b.last_emptied_by_name || 'okänd'}. ` : 'Ingen tömning registrerad. ') +
      'Dra korgen i kartan för att flytta den.';
    $('#bin-delete').hidden = false;
    renderBinList();
    renderMap(false);
    if (pan) map.setView([b.lat, b.lng], Math.max(map.getZoom(), 17));
  }

  function selectTask(id, pan = false) {
    const t = state.tasks.find((x) => x.id === id);
    if (!t) return;
    closeAll();
    state.taskId = id;
    state.points = t.polygon.map((p) => [...p]);
    const f = $('#task-form');
    f.hidden = false;
    $('#task-form-title').textContent = 'Ändra yta';
    $('#task-kind-label').textContent = KIND_LABEL[t.kind];
    $('#task-kind-label').className = `kind-big ${t.kind}`;
    f.kind.value = t.kind;
    f.name.value = t.name;
    f.note.value = t.note;
    f.area_id.value = t.area_id == null ? String(state.areas[0]?.id ?? '') : String(t.area_id);
    f.sort_order.value = t.sort_order ?? '';
    $('#task-meta').textContent = t.last_done_at
      ? `Senast klar ${fmt(t.last_done_at)} av ${t.last_done_by_name || 'okänd'}`
      : 'Inte utförd än';
    $('#task-delete').hidden = false;
    setMode('editTask');
    renderBinList();
    renderMap(false);
    if (pan) map.fitBounds(t.polygon, { padding: [60, 60], maxZoom: 18 });
  }

  $('#task-form').kind.addEventListener('change', () => {
    const k = $('#task-form').kind.value;
    $('#task-kind-label').textContent = KIND_LABEL[k];
    $('#task-kind-label').className = `kind-big ${k}`;
    renderMap(false);
  });

  // Ändrade koordinater i fälten flyttar markören direkt.
  ['lat', 'lng'].forEach((k) =>
    $('#bin-form')[k].addEventListener('change', () => {
      const f = $('#bin-form');
      const lat = parseFloat(f.lat.value), lng = parseFloat(f.lng.value);
      if (Number.isNaN(lat) || Number.isNaN(lng)) return;
      if (state.selectedId === 'new') { drawNewMarker([lat, lng]); setMode('binPlaced'); }
      else { state.dirtyPos = [lat, lng]; renderMap(false); }
    })
  );

  $('#bin-form').addEventListener('submit', guard(async (ev) => {
    ev.preventDefault();
    const f = ev.target;
    if (!f.lat.value || !f.lng.value) throw new Error('Klicka i kartan där korgen står.');
    const body = {
      name: f.name.value.trim(),
      area_id: f.area_id.value === 'none' ? null : Number(f.area_id.value),
      status: f.status.value,
      lock_method: f.lock_method.value.trim() || 'nyckel',
      lat: Number(f.lat.value),
      lng: Number(f.lng.value),
    };
    const saved = state.selectedId === 'new'
      ? await api('POST', '/api/bins', body)
      : await api('PATCH', `/api/bins/${state.selectedId}`, body);
    toast(`Korgen sparades: ${saved.name}`);
    closeAll();
    await loadAreas();
    await loadBins(false);
    if (state.bins.some((b) => b.id === saved.id)) selectBin(saved.id);
  }));

  $('#bin-delete').addEventListener('click', guard(async () => {
    const b = state.bins.find((x) => x.id === state.selectedId);
    if (!b || !confirm(`Ta bort "${b.name}"?\n\nOm korgen har tömningshistorik arkiveras den i stället, så att loggen finns kvar.`)) return;
    const r = await api('DELETE', `/api/bins/${b.id}`);
    toast(r.archived ? 'Korgen arkiverades (historiken finns kvar).' : 'Korgen togs bort.');
    closeAll();
    await loadAreas();
    await loadBins(false);
  }));

  $('#task-form').addEventListener('submit', guard(async (ev) => {
    ev.preventDefault();
    const f = ev.target;
    if (state.points.length < 3) throw new Error('Klicka ut ytans hörn i kartan först (minst 3).');
    const body = {
      kind: f.kind.value,
      name: f.name.value.trim(),
      note: f.note.value.trim(),
      area_id: Number(f.area_id.value),
      sort_order: f.sort_order.value ? Number(f.sort_order.value) : null,
      polygon: state.points,
    };
    const saved = state.taskId === 'new'
      ? await api('POST', '/api/tasks', body)
      : await api('PATCH', `/api/tasks/${state.taskId}`, body);
    toast(`Ytan sparades: ${saved.name}`);
    closeAll();
    await loadBins(false);
  }));

  $('#task-delete').addEventListener('click', guard(async () => {
    const t = state.tasks.find((x) => x.id === state.taskId);
    if (!t || !confirm(`Ta bort ytan "${t.name}"?\n\nHar den utförda uppgifter i loggen arkiveras den i stället, så att loggen finns kvar.`)) return;
    const r = await api('DELETE', `/api/tasks/${t.id}`);
    toast(r.archived ? 'Ytan arkiverades (historiken finns kvar).' : 'Ytan togs bort.');
    closeAll();
    await loadBins(false);
  }));

  // ---- Nytt ärende från admin (fliken Karta)
  let newIssueMarker = null;
  function placeIssue(latlng) {
    state.issuePos = latlng;
    if (newIssueMarker) newIssueMarker.remove();
    const sev = $('#issue-form').severity.value || 'medel';
    newIssueMarker = L.marker(latlng, { draggable: true, icon: issueIcon({ severity: sev, status: 'oppen' }, true) }).addTo(map);
    newIssueMarker.on('dragend', () => {
      const p = newIssueMarker.getLatLng();
      state.issuePos = [Number(p.lat.toFixed(6)), Number(p.lng.toFixed(6))];
      showIssuePos();
    });
    showIssuePos();
  }
  function showIssuePos() {
    const p = state.issuePos;
    $('#issue-pos').textContent = p ? `Plats: ${p[0].toFixed(5)}, ${p[1].toFixed(5)}` : 'Klicka i kartan där ärendet är.';
  }
  $$('#issue-form input[name="severity"]').forEach((r) =>
    r.addEventListener('change', () => { if (state.issuePos) placeIssue(state.issuePos); })
  );
  $('#issue-form').area_id.addEventListener('change', guard(showRecipients));

  // Vem får ärendet? De som valt leget i appen idag. Servern räknar ut det (current_area_today).
  async function showRecipients() {
    state.staff = await api('GET', '/api/staff');
    const areaId = Number($('#issue-form').area_id.value);
    const names = state.staff.filter((s) => s.active && s.current_area_today && s.current_area_id === areaId).map((s) => s.name);
    $('#issue-recipients').textContent = names.length
      ? `Går till: ${names.join(', ')} (har leget idag). De får en notis i appen.`
      : 'Ingen har valt det här leget i appen idag. Ärendet syns för den som väljer leget.';
  }

  $('#issue-form').addEventListener('submit', guard(async (ev) => {
    ev.preventDefault();
    const f = ev.target;
    if (!state.issuePos) throw new Error('Klicka i kartan där ärendet är.');
    const saved = await api('POST', '/api/issues', {
      area_id: Number(f.area_id.value),
      lat: state.issuePos[0],
      lng: state.issuePos[1],
      severity: f.severity.value,
      description: f.description.value.trim(),
    });
    toast(`Ärendet skickades till ${saved.area_name || 'leget'}.`);
    closeAll();
    await loadIssues(false);
  }));

  // Knappen "+ Korg" visar samma papperskorgssymbol som kartan.
  $$('.add-btn .sym-bin').forEach((el) => { el.innerHTML = BIN_SVG; });

  // Förklaring i kartans hörn: vad som är korg och vad som är yta.
  const legend = L.control({ position: 'bottomleft' });
  legend.onAdd = () => {
    const div = L.DomUtil.create('div', 'legend');
    div.innerHTML = `<strong>Förklaring</strong>
      <div><span class="sym sym-bin" aria-hidden="true">${BIN_SVG}</span> Korg</div>
      <div><span class="sym sym-plocka" aria-hidden="true"></span> Plocka skräp (heldragen kant)</div>
      <div><span class="sym sym-blasa" aria-hidden="true"></span> Blås till sopmaskin (streckad kant)</div>
      <div><span class="sym sym-issue" aria-hidden="true">!</span> Öppet ärende (H = hög, M = medel, L = låg)</div>`;
    return div;
  };
  legend.addTo(map);

  // ------------------------------------------------------------------ Ärenden
  // Personalen skapar ärenden i appen (med bild och nivå). Admin ser alla här, sorterade på nivå,
  // och kan avsluta, öppna igen, ändra nivå och ta bort. Servern kontrollerar behörigheten.
  const issues = {
    list: [], // det som visas i fliken (filtrerat)
    open: [], // alla öppna, för kartan på fliken Karta och räknaren i fliken
    selectedId: null,
    seen: null, // id för ärenden vi redan sett (för "nytt ärende"-meddelandet)
    photoUrls: [],
  };
  const issueLayer = L.layerGroup().addTo(issueMap);
  const openIssueLayer = L.layerGroup().addTo(map);
  const SEV_LETTER = { hog: 'H', medel: 'M', lag: 'L' };

  function issueIcon(i, selected) {
    const closed = i.status === 'avslutad';
    const cls = ['issue-pin', closed ? 'closed' : i.severity, selected ? 'selected' : ''].join(' ');
    const size = selected ? 40 : 32;
    return L.divIcon({
      className: '',
      html: `<div class="${cls}"><span>${closed ? '✓' : '!'}</span><span class="sev-badge">${esc(SEV_LETTER[i.severity] || '')}</span></div>`,
      iconSize: [size, size],
      iconAnchor: [size / 2, size / 2],
    });
  }
  const sevTag = (sev) => `<span class="sev ${esc(sev)}">${esc(SEV_LABEL[sev] || sev)}</span>`;

  function issueQuery() {
    const p = new URLSearchParams({ limit: '1000' });
    const st = $('#issue-status').value, area = $('#issue-area').value, sev = $('#issue-sev').value;
    if (st) p.set('status', st);
    if (area && area !== 'all') p.set('area_id', area);
    if (sev) p.set('severity', sev);
    return `/api/issues?${p}`;
  }

  async function loadIssues(fit) {
    const [list, open] = await Promise.all([api('GET', issueQuery()), api('GET', '/api/issues?status=oppen&limit=1000')]);
    issues.list = list;
    issues.open = open;
    // Meddela om nya ärenden från personalen sedan förra hämtningen.
    if (issues.seen) {
      const fresh = open.filter((i) => !issues.seen.has(i.id) && i.source === 'personal');
      if (fresh.length === 1) toast(`Nytt ärende (${SEV_LABEL[fresh[0].severity]}) från ${fresh[0].created_by_name || 'personalen'}: ${fresh[0].description || 'utan text'}`);
      else if (fresh.length > 1) toast(`${fresh.length} nya ärenden från personalen.`);
    }
    issues.seen = new Set([...(issues.seen || []), ...open.map((i) => i.id)]);
    const high = open.filter((i) => i.severity === 'hog').length;
    const badge = $('#issue-badge');
    badge.hidden = open.length === 0;
    badge.textContent = high ? `${open.length} · ${high} hög` : String(open.length);
    badge.classList.toggle('high', high > 0);
    renderIssueList();
    renderIssueMaps(fit);
    if (issues.selectedId != null) {
      const cur = issues.list.find((i) => i.id === issues.selectedId) || issues.open.find((i) => i.id === issues.selectedId);
      if (cur) renderIssueDetail(cur, false); else closeIssue();
    }
  }

  function renderIssueList() {
    $('#issue-count').textContent = `(${issues.list.length})`;
    $('#issue-list').innerHTML = issues.list.length
      ? issues.list
          .map(
            (i) => `<li data-id="${i.id}" class="${i.id === issues.selectedId ? 'selected' : ''} ${i.status === 'avslutad' ? 'is-closed' : ''}">
              ${i.status === 'avslutad' ? '<span class="sev closed">Avslutad</span>' : sevTag(i.severity)}
              <span class="name">${esc(i.description || 'Utan beskrivning')}</span>
              <span class="muted small">${esc(i.area_name || 'inget leg')} · ${fmt(i.created_at)}${i.photos.length ? ' · 📷' + i.photos.length : ''}</span></li>`
          )
          .join('')
      : '<li class="muted">Inga ärenden för valt filter.</li>';
  }
  $('#issue-list').addEventListener('click', (ev) => {
    const li = ev.target.closest('li[data-id]');
    if (li) selectIssue(Number(li.dataset.id), true);
  });
  ['#issue-status', '#issue-area', '#issue-sev'].forEach((sel) => $(sel).addEventListener('change', guard(() => loadIssues(true))));

  function renderIssueMaps(fit) {
    issueLayer.clearLayers();
    for (const i of issues.list) {
      L.marker([i.lat, i.lng], { icon: issueIcon(i, i.id === issues.selectedId), title: i.description, zIndexOffset: i.id === issues.selectedId ? 1000 : 0 })
        .bindTooltip(`${esc(SEV_LABEL[i.severity])}: ${esc(i.description || 'Utan beskrivning')}`)
        .on('click', () => selectIssue(i.id))
        .addTo(issueLayer);
    }
    if (fit) {
      const pts = issues.list.map((i) => [i.lat, i.lng]);
      if (pts.length > 1) issueMap.fitBounds(pts, { padding: [40, 40], maxZoom: 17 });
      else if (pts.length === 1) issueMap.setView(pts[0], 17);
    }
    // Öppna ärenden syns också på fliken Karta (bara de i leget som visas där).
    openIssueLayer.clearLayers();
    const leg = currentLeg();
    for (const i of issues.open) {
      if (leg && String(i.area_id) !== leg) continue;
      L.marker([i.lat, i.lng], { icon: issueIcon(i, false), title: i.description })
        .bindTooltip(`Ärende, ${esc(SEV_LABEL[i.severity])}: ${esc(i.description || 'Utan beskrivning')}`)
        .on('click', () => { if (!state.mode) { $('.tabs button[data-tab="issues"]').click(); selectIssue(i.id, true); } })
        .addTo(openIssueLayer);
    }
  }

  function selectIssue(id, pan = false) {
    const i = issues.list.find((x) => x.id === id) || issues.open.find((x) => x.id === id);
    if (!i) return;
    issues.selectedId = id;
    renderIssueDetail(i, true);
    renderIssueList();
    renderIssueMaps(false);
    if (pan) issueMap.setView([i.lat, i.lng], Math.max(issueMap.getZoom(), 17));
  }

  function closeIssue() {
    issues.selectedId = null;
    $('#issue-detail').hidden = true;
    clearPhotos();
    renderIssueList();
    renderIssueMaps(false);
  }

  function clearPhotos() {
    issues.photoUrls.forEach((u) => URL.revokeObjectURL(u));
    issues.photoUrls = [];
    $('#issue-photos').innerHTML = '';
  }

  function renderIssueDetail(i, reloadPhotos) {
    const closed = i.status === 'avslutad';
    $('#issue-detail').hidden = false;
    $('#issue-title').innerHTML = `${closed ? '<span class="sev closed">Avslutad</span>' : sevTag(i.severity)} Ärende #${i.id}`;
    $('#issue-meta').textContent =
      `${i.area_name || 'Inget leg'} · ${i.source === 'admin' ? 'Skapat av admin' : 'Rapporterat'} av ${i.created_by_name || 'okänd'} ${fmt(i.created_at)}` +
      (i.received_at && i.source === 'personal' ? ` (servern fick det ${fmt(i.received_at)})` : '');
    $('#issue-desc').textContent = i.description || 'Ingen beskrivning.';
    $('#issue-closed').textContent = closed
      ? `Avslutat ${fmt(i.closed_at)} av ${i.closed_by_name || 'okänd'}${i.close_note ? `: ”${i.close_note}”` : ''}`
      : '';
    $('#issue-edit-sev').value = i.severity;
    areaOptions($('#issue-edit-area'), { none: false });
    $('#issue-edit-area').value = String(i.area_id ?? '');
    $('#issue-close').hidden = closed;
    $('#issue-note-label').hidden = closed;
    $('#issue-reopen').hidden = !closed;
    if (reloadPhotos) { $('#issue-note').value = ''; guard(() => loadPhotos(i))(); }
  }

  // Bilderna kräver inloggning, så de hämtas med token och visas som blob-adresser (CSP tillåter blob:).
  async function loadPhotos(i) {
    clearPhotos();
    const box = $('#issue-photos');
    for (const p of i.photos) {
      const res = await api('GET', `/api/issues/${i.id}/photos/${p.id}`, null, { raw: true });
      if (issues.selectedId !== i.id) return; // admin valde ett annat ärende under tiden
      const url = URL.createObjectURL(await res.blob());
      issues.photoUrls.push(url);
      const fig = document.createElement('figure');
      const img = document.createElement('img');
      img.src = url;
      img.alt = p.kind === 'avslut' ? 'Bild vid avslut' : 'Bild från rapporten';
      img.addEventListener('click', () => fig.classList.toggle('big'));
      const cap = document.createElement('figcaption');
      cap.textContent = `${p.kind === 'avslut' ? 'Vid avslut' : 'Rapport'} · ${fmt(p.created_at)} · klicka för större`;
      fig.append(img, cap);
      box.append(fig);
    }
  }

  async function patchIssue(body, msg) {
    if (issues.selectedId == null) return;
    await api('PATCH', `/api/issues/${issues.selectedId}`, body);
    toast(msg);
    await loadIssues(false);
  }
  $('#issue-save').addEventListener('click', guard(() =>
    patchIssue({ severity: $('#issue-edit-sev').value, area_id: Number($('#issue-edit-area').value) }, 'Ärendet sparades.')
  ));
  $('#issue-close').addEventListener('click', guard(() =>
    patchIssue({ status: 'avslutad', close_note: $('#issue-note').value.trim() }, 'Ärendet avslutades.')
  ));
  $('#issue-reopen').addEventListener('click', guard(() => patchIssue({ status: 'oppen' }, 'Ärendet öppnades igen.')));
  $('#issue-delete').addEventListener('click', guard(async () => {
    if (issues.selectedId == null || !confirm('Ta bort ärendet och dess bilder? Det går inte att ångra.')) return;
    await api('DELETE', `/api/issues/${issues.selectedId}`);
    toast('Ärendet togs bort.');
    closeIssue();
    await loadIssues(false);
  }));

  let issueTimer = null;
  function startIssuePolling() {
    clearInterval(issueTimer);
    issueTimer = setInterval(() => { if (state.token && !document.hidden) guard(() => loadIssues(false))(); }, ISSUE_POLL_MS);
  }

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

  // ------------------------------------------------------------------ Ordning
  // Admin bestämmer tömningsordningen i ett leg. Servern kontrollerar att bara admin får spara.
  const plan = {
    areaId: null,
    bins: [], // korgar i leget
    order: [], // korg-id i den ordning admin ser just nu (osparad)
    savedOrder: [],
    tasks: [], // visas bara som bakgrund på kartan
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

    planLayer.clearLayers();
    for (const t of plan.tasks) {
      L.polygon(t.polygon, { ...taskStyle(t, false), interactive: false }).addTo(planLayer);
    }
    plan.order.forEach((id, i) => {
      const b = byId.get(id);
      L.marker([b.lat, b.lng], { icon: numberIcon(i + 1), title: b.name }).bindTooltip(`${i + 1}. ${esc(b.name)}`).addTo(planLayer);
    });
    if (fit) {
      const pts = plan.bins.map((b) => [b.lat, b.lng]);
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
    await guard(async () => { await loadAreas(); await loadBins(true); await loadIssues(false); })();
    startIssuePolling();
  }

  if (state.token) start();
  else logout();
})();
