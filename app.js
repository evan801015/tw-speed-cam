(() => {
  'use strict';

  // ==================== 常數與標籤 ====================
  const STORAGE_KEY_SETTINGS = 'tw_speedcam_settings_v1';
  const STORAGE_KEY_OVERRIDES = 'tw_speedcam_overrides_v1';

  const TYPE_LABELS = {
    speed: '固定測速',
    tech_enforcement: '科技執法',
    section_speed: '區間測速',
    red_light: '闖紅燈照相',
    mobile_laser: '移動／雷射熱點',
    parking_tech: '違停科技執法'
  };

  const LEVEL_LABELS = {
    elevated: '高架／快速／國道',
    surface: '平面道路',
    tunnel: '隧道／地下道',
    bridge: '橋樑',
    ramp: '交流道／匝道'
  };

  const DEFAULT_SETTINGS = {
    voice: true,
    quietUnderLimit: false,
    mobileLaser: true,
    parkingTech: false,
    autoRevertMode: true,
    roadSpeedLimit: true,
    distMult: 1.0,
    tolerance: 5
  };

  // ==================== 應用狀態 ====================
  const state = {
    cameras: [],
    grid: new Map(), // 0.02° 空間網格索引 (~2.2km)
    settings: loadJSON(STORAGE_KEY_SETTINGS, DEFAULT_SETTINGS),
    overrides: loadJSON(STORAGE_KEY_OVERRIDES, { ignoredIds: [], customCameras: [] }),

    // 路層模式：'auto' | 'elevated' | 'surface'
    roadMode: 'auto',
    autoInferredLevel: 'surface', // 自動推測目前在高架還是平面
    highSpeedStreak: 0,
    elevatedClearStreak: 0,
    manualModeTravelM: 0,
    stationarySince: null,

    // 定位與監控狀態
    monitoring: false,
    watchId: null,
    wakeLock: null,
    hudMode: false,

    // 最新車體遙測
    pos: null, // { lat, lng, speedKmh, heading, altitude, altitudeAccuracy, timestamp }
    prevPos: null,
    roadName: null,
    roadSpeedLimit: null,
    osmLastQuery: { lat: null, lng: null, level: null, time: 0, inFlight: false },
    osmCache: new Map(),

    // 警報冷卻追蹤
    activeAlertCam: null,
    spokenStage: new Map(), // camId -> 0 (none) | 1 (approaching) | 2 (urgent overspeed)

    // 區間測速追蹤
    sectionTrack: null, // { cam, startTime, totalDist, samples }

    // 模擬器狀態
    sim: {
      active: false,
      timer: null,
      routeName: '',
      waypoints: [],
      segIdx: 0,
      segProgressM: 0,
      speedKmh: 70,
      altitudeM: 18
    }
  };

  // ==================== DOM 參照 ====================
  const $ = (id) => document.getElementById(id);
  const el = {
    app: $('app'),
    gpsDot: $('gpsDot'),
    gpsStatus: $('gpsStatus'),
    effectiveLevelPill: $('effectiveLevelPill'),
    headingText: $('headingText'),
    altText: $('altText'),
    roadNameText: $('roadNameText'),
    dbCountText: $('dbCountText'),
    roadLimitBadge: $('roadLimitBadge'),
    roadLimitCircle: $('roadLimitCircle'),

    alertCard: $('alertCard'),
    alertStandbyView: $('alertStandbyView'),
    nextCamPreview: $('nextCamPreview'),
    alertActiveView: $('alertActiveView'),
    alertTypeBadge: $('alertTypeBadge'),
    alertLevelBadge: $('alertLevelBadge'),
    alertDirText: $('alertDirText'),
    btnIgnoreCam: $('btnIgnoreCam'),
    alertSpeedSign: $('alertSpeedSign'),
    alertDistNum: $('alertDistNum'),
    alertOverTag: $('alertOverTag'),
    alertAddress: $('alertAddress'),
    alertItems: $('alertItems'),
    alertDistBar: $('alertDistBar'),

    sectionBanner: $('sectionBanner'),
    sectionRoad: $('sectionRoad'),
    sectionAvgSpeed: $('sectionAvgSpeed'),
    sectionRemDist: $('sectionRemDist'),
    btnClearSection: $('btnClearSection'),

    speedoRing: $('speedoRing'),
    speedValue: $('speedValue'),
    speedSubHint: $('speedSubHint'),
    evaBackdrop: $('evaBackdrop'),
    evaCruiseBackdrop: $('evaCruiseBackdrop'),
    ledGpsStack: $('ledGpsStack'),
    ledGpsVal: $('ledGpsVal'),
    ledSpdStack: $('ledSpdStack'),
    ledSpdVal: $('ledSpdVal'),
    evaTopEn: $('evaTopEn'),
    evaBotEn: $('evaBotEn'),
    evaZhLeft: $('evaZhLeft'),
    evaZhRight: $('evaZhRight'),

    simBar: $('simBar'),
    simRouteLabel: $('simRouteLabel'),
    btnStopSim: $('btnStopSim'),
    simSpeedSlider: $('simSpeedSlider'),
    simSpeedReadout: $('simSpeedReadout'),

    btnModeAuto: $('btnModeAuto'),
    btnModeElevated: $('btnModeElevated'),
    btnModeSurface: $('btnModeSurface'),
    btnModeTrigger: $('btnModeTrigger'),
    modeTriggerIcon: $('modeTriggerIcon'),
    modeTriggerLabel: $('modeTriggerLabel'),
    roadModeMenu: $('roadModeMenu'),
    modeMenuBackdrop: $('modeMenuBackdrop'),

    btnToggleMonitor: $('btnToggleMonitor'),
    monitorBtnLabel: $('monitorBtnLabel'),
    btnHud: $('btnHud'),
    btnMarkCam: $('btnMarkCam'),
    btnOpenSim: $('btnOpenSim'),
    btnOpenSettings: $('btnOpenSettings'),

    toast: $('toast'),
    drawerBackdrop: $('drawerBackdrop'),
    drawer: $('drawer'),
    drawerTitle: $('drawerTitle'),
    btnCloseDrawer: $('btnCloseDrawer'),
    simDrawerBody: $('simDrawerBody'),
    settingsDrawerBody: $('settingsDrawerBody'),
    btnTestVoice: $('btnTestVoice'),

    optVoice: $('optVoice'),
    optQuietUnderLimit: $('optQuietUnderLimit'),
    optMobileLaser: $('optMobileLaser'),
    optParkingTech: $('optParkingTech'),
    optAutoRevertMode: $('optAutoRevertMode'),
    optRoadSpeedLimit: $('optRoadSpeedLimit'),
    optDistMult: $('optDistMult'),
    optDistMultVal: $('optDistMultVal'),
    optTolerance: $('optTolerance'),
    optToleranceVal: $('optToleranceVal'),
    customCount: $('customCount'),
    ignoredCount: $('ignoredCount'),
    btnExportOverrides: $('btnExportOverrides'),
    btnResetIgnored: $('btnResetIgnored')
  };

  // ==================== 音效與中文語音引擎 ====================
  let audioCtx = null;

  function unlockAudio() {
    try {
      const AC = window.AudioContext || window.webkitAudioContext;
      if (AC && !audioCtx) {
        audioCtx = new AC();
      }
      if (audioCtx && audioCtx.state === 'suspended') {
        audioCtx.resume();
      }
    } catch (_) {}
  }

  function playTone(type = 'soft') {
    if (!audioCtx) unlockAudio();
    if (!audioCtx) return;
    try {
      const now = audioCtx.currentTime;
      const playBeep = (freq, startOffset, dur, gainPeak = 0.16, wave = 'sine') => {
        const osc = audioCtx.createOscillator();
        const gain = audioCtx.createGain();
        osc.type = wave;
        osc.frequency.setValueAtTime(freq, now + startOffset);
        gain.gain.setValueAtTime(0.001, now + startOffset);
        gain.gain.exponentialRampToValueAtTime(gainPeak, now + startOffset + 0.015);
        gain.gain.exponentialRampToValueAtTime(0.001, now + startOffset + dur);
        osc.connect(gain);
        gain.connect(audioCtx.destination);
        osc.start(now + startOffset);
        osc.stop(now + startOffset + dur + 0.02);
      };

      if (type === 'click') {
        playBeep(660, 0, 0.08, 0.12, 'triangle');
      } else if (type === 'soft') {
        playBeep(880, 0, 0.12, 0.15, 'sine');
        playBeep(1174, 0.13, 0.16, 0.14, 'sine');
      } else if (type === 'danger') {
        playBeep(1046, 0, 0.11, 0.24, 'square');
        playBeep(880, 0.14, 0.11, 0.24, 'square');
        playBeep(1046, 0.28, 0.16, 0.26, 'square');
      }
    } catch (_) {}
  }

  function speak(text, urgent = false) {
    if (!state.settings.voice || !('speechSynthesis' in window)) return;
    try {
      if (urgent) window.speechSynthesis.cancel();
      const u = new SpeechSynthesisUtterance(text);
      u.lang = 'zh-TW';
      u.rate = urgent ? 1.12 : 1.05;
      u.pitch = 1.0;
      const voices = window.speechSynthesis.getVoices();
      const twVoice = voices.find((v) => /zh[-_]TW/i.test(v.lang)) || voices.find((v) => /zh/i.test(v.lang));
      if (twVoice) u.voice = twVoice;
      window.speechSynthesis.speak(u);
    } catch (_) {}
  }

  // ==================== 地理幾何計算 ====================
  const DEG2RAD = Math.PI / 180;
  const RAD2DEG = 180 / Math.PI;

  function haversineMeters(lat1, lng1, lat2, lng2) {
    const R = 6371000;
    const dLat = (lat2 - lat1) * DEG2RAD;
    const dLng = (lng2 - lng1) * DEG2RAD;
    const a =
      Math.sin(dLat / 2) * Math.sin(dLat / 2) +
      Math.cos(lat1 * DEG2RAD) * Math.cos(lat2 * DEG2RAD) * Math.sin(dLng / 2) * Math.sin(dLng / 2);
    return R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
  }

  function bearingDeg(lat1, lng1, lat2, lng2) {
    const y = Math.sin((lng2 - lng1) * DEG2RAD) * Math.cos(lat2 * DEG2RAD);
    const x =
      Math.cos(lat1 * DEG2RAD) * Math.sin(lat2 * DEG2RAD) -
      Math.sin(lat1 * DEG2RAD) * Math.cos(lat2 * DEG2RAD) * Math.cos((lng2 - lng1) * DEG2RAD);
    return (Math.atan2(y, x) * RAD2DEG + 360) % 360;
  }

  function offsetPoint(lat, lng, distM, bearing) {
    const R = 6371000;
    const br = bearing * DEG2RAD;
    const lat1 = lat * DEG2RAD;
    const lng1 = lng * DEG2RAD;
    const dr = distM / R;
    const lat2 = Math.asin(Math.sin(lat1) * Math.cos(dr) + Math.cos(lat1) * Math.sin(dr) * Math.cos(br));
    const lng2 = lng1 + Math.atan2(Math.sin(br) * Math.sin(dr) * Math.cos(lat1), Math.cos(dr) - Math.sin(lat1) * Math.sin(lat2));
    return { lat: lat2 * RAD2DEG, lng: lng2 * RAD2DEG };
  }

  function angleDiff(a, b) {
    let d = Math.abs(a - b) % 360;
    return d > 180 ? 360 - d : d;
  }

  function headingToCardinal(deg) {
    if (deg === null || deg === undefined || Number.isNaN(deg)) return '--';
    const dirs = ['北', '東北', '東', '東南', '南', '西南', '西', '西北'];
    return dirs[Math.round(((deg % 360) / 45)) % 8];
  }

  // ==================== 資料載入與空間網格索引 ====================
  const GRID_STEP = 0.02; // 約 2.2 公里

  function buildSpatialIndex() {
    state.grid.clear();
    const ignoredSet = new Set(state.overrides.ignoredIds || []);
    const merged = [
      ...state.cameras.filter((c) => !ignoredSet.has(c.id)),
      ...(state.overrides.customCameras || [])
    ];
    for (const cam of merged) {
      const gx = Math.floor(cam.lat / GRID_STEP);
      const gy = Math.floor(cam.lng / GRID_STEP);
      const key = `${gx}_${gy}`;
      if (!state.grid.has(key)) state.grid.set(key, []);
      state.grid.get(key).push(cam);
    }
    el.dbCountText.textContent = `${merged.length} 點位`;
    updatePersonalStatsUI();
  }

  function queryNearbyCameras(lat, lng) {
    const gx = Math.floor(lat / GRID_STEP);
    const gy = Math.floor(lng / GRID_STEP);
    const results = [];
    for (let dx = -1; dx <= 1; dx++) {
      for (let dy = -1; dy <= 1; dy++) {
        const bucket = state.grid.get(`${gx + dx}_${gy + dy}`);
        if (bucket) {
          for (let i = 0; i < bucket.length; i++) results.push(bucket[i]);
        }
      }
    }
    return results;
  }

  async function loadCameraDatabase() {
    let loaded = null;
    if (window.location.protocol !== 'file:') {
      try {
        const res = await fetch('data/cameras.json', { cache: 'no-cache' });
        if (res.ok) loaded = await res.json();
      } catch (_) {}
    }
    if (!loaded && window.CAMERAS_DATA) {
      loaded = window.CAMERAS_DATA;
    }
    if (loaded && Array.isArray(loaded.cameras)) {
      state.cameras = loaded.cameras;
      buildSpatialIndex();
      el.nextCamPreview.textContent = `已載入全台 ${state.cameras.length} 筆執法點位（${loaded.version || '最新'}），點擊「開始監控」上路`;
    } else {
      el.dbCountText.textContent = '無資料';
      el.nextCamPreview.textContent = '無法載入點位資料，請先執行 scripts/fetch_and_build.ps1';
    }
  }

  // ==================== 路層判斷與邊緣快切邏輯 ====================
  function getEffectiveRoadLevel() {
    if (state.roadMode === 'elevated') return 'elevated';
    if (state.roadMode === 'surface') return 'surface';
    return state.autoInferredLevel;
  }

  function hasNearbyElevatedCorridor(lat, lng, radiusM = 1200) {
    const nearby = queryNearbyCameras(lat, lng);
    for (const cam of nearby) {
      if (cam.roadLevel === 'elevated' || cam.roadLevel === 'ramp') {
        if (haversineMeters(lat, lng, cam.lat, cam.lng) <= radiusM) return true;
      }
    }
    return false;
  }

  function updateAutoRoadLevel(pos, prevPos) {
    const now = pos.timestamp || Date.now();
    if (prevPos) {
      const step = haversineMeters(prevPos.lat, prevPos.lng, pos.lat, pos.lng);
      if (step < 500 && state.roadMode !== 'auto') {
        state.manualModeTravelM += step;
      }
    }

    // 1. 靜止超過 15 分鐘 -> 視為行程結束重設回自動平面
    if (pos.speedKmh < 3) {
      if (!state.stationarySince) state.stationarySince = now;
      if (now - state.stationarySince >= 15 * 60 * 1000) {
        state.autoInferredLevel = 'surface';
        if (state.roadMode !== 'auto' && state.settings.autoRevertMode) {
          setRoadMode('auto', false);
          showToast('已靜止超過 15 分鐘，重設為自動模式');
        }
        state.stationarySince = null;
        return;
      }
    } else {
      state.stationarySince = null;
    }

    // 2. 高速巡航（>= 80 km/h 持續）：無縫交棒成「自動｜高架」（畫面不跳層）
    if (pos.speedKmh >= 80) {
      state.highSpeedStreak++;
      state.elevatedClearStreak = 0;
      if (state.highSpeedStreak >= 12) {
        state.autoInferredLevel = 'elevated';
        if (state.settings.autoRevertMode) {
          if (state.roadMode === 'elevated') {
            setRoadMode('auto', false);
            showToast('高速穩定，已無縫交棒「自動｜高架」');
          } else if (state.roadMode === 'surface' && pos.speedKmh >= 85) {
            setRoadMode('auto', false);
            showToast('偵測已進入高速路段 → 切回自動模式');
            speak('偵測進入高速路段，切回自動模式', false);
          }
        }
      }
      return;
    } else {
      state.highSpeedStreak = 0;
    }

    // 3. 遠離高架走廊判定（高架塞車時仍在走廊內，絕不踢回平面）
    const inElevatedArea = hasNearbyElevatedCorridor(pos.lat, pos.lng, 1200);
    if (!inElevatedArea && pos.speedKmh >= 5 && pos.speedKmh < 55) {
      state.elevatedClearStreak++;
      if (state.elevatedClearStreak >= 12) {
        if (state.roadMode === 'auto' && state.autoInferredLevel === 'elevated') {
          state.autoInferredLevel = 'surface';
          showToast('已遠離高架走廊 → 自動切回平面');
        } else if (state.roadMode === 'elevated' && state.settings.autoRevertMode && state.manualModeTravelM >= 500) {
          state.autoInferredLevel = 'surface';
          setRoadMode('auto', false);
          showToast('已離開高架區域 → 切回自動模式');
          speak('已離開高架，切回自動模式', false);
        }
      }
    } else {
      state.elevatedClearStreak = 0;
    }
  }

  function setRoadMode(mode, announce = true) {
    state.roadMode = mode;
    state.elevatedClearStreak = 0;
    state.highSpeedStreak = 0;
    state.manualModeTravelM = 0;

    if (mode === 'elevated') state.autoInferredLevel = 'elevated';
    else if (mode === 'surface') state.autoInferredLevel = 'surface';

    // 更新左下角圓形按鍵，並只在右側展開其餘兩個選項（自動時只顯示 高架／平面）
    const meta = {
      auto:     { icon: '◎', label: '自動', cls: 'active-auto' },
      elevated: { icon: '▲', label: '高架', cls: 'active-elevated' },
      surface:  { icon: '▬', label: '平面', cls: 'active-surface' }
    }[mode];
    el.btnModeTrigger.className = `mode-trigger ${meta.cls}`;
    el.modeTriggerIcon.textContent = meta.icon;
    el.modeTriggerLabel.textContent = meta.label;

    el.btnModeAuto.classList.toggle('hidden', mode === 'auto');
    el.btnModeElevated.classList.toggle('hidden', mode === 'elevated');
    el.btnModeSurface.classList.toggle('hidden', mode === 'surface');
    closeRoadModeMenu();

    updateRoadLevelBadge();

    if (announce) {
      playTone('click');
      const label = mode === 'auto' ? '自動偵測模式' : mode === 'elevated' ? '高架快速模式' : '平面道路模式';
      showToast(`已切換：${label}`);
      speak(`已切換${label}`, true);
    }

    // 立即以目前位置重算警報與路段速限
    if (state.pos) {
      evaluateAlerts(state.pos);
      lookupOsmRoadLimit(state.pos, true);
    }
  }

  // ==================== OpenStreetMap 免費路段速限與路名查詢 ====================
  const OSM_EXCLUDED_HW = new Set(['footway', 'cycleway', 'steps', 'path', 'pedestrian', 'service', 'track', 'bridleway', 'corridor', 'construction', 'proposed']);

  function parseOsmMaxspeed(raw) {
    if (!raw) return null;
    const s = String(raw).trim().toUpperCase();
    if (s.includes('TW:URBAN')) return 50;
    if (s.includes('TW:RURAL')) return 60;
    const m = s.match(/^(\d{2,3})/);
    if (m) {
      const v = Number(m[1]);
      if (v >= 20 && v <= 120) return v;
    }
    return null;
  }

  function renderRoadLimitUI() {
    el.roadLimitBadge.classList.toggle('hidden', !state.settings.roadSpeedLimit);
    if (!state.settings.roadSpeedLimit) {
      el.roadNameText.classList.add('hidden');
      return;
    }
    if (state.roadName) {
      el.roadNameText.textContent = state.roadName;
      el.roadNameText.classList.remove('hidden');
    } else {
      el.roadNameText.classList.add('hidden');
    }

    const activeLim = (state.activeAlertCam && state.activeAlertCam.speedLimit) || state.roadSpeedLimit;
    const speedKmh = state.pos ? state.pos.speedKmh : 0;
    const overRoad = !state.activeAlertCam && activeLim && speedKmh > activeLim + state.settings.tolerance;

    el.roadLimitBadge.classList.toggle('over-limit', Boolean(overRoad));
    if (activeLim) {
      el.roadLimitCircle.textContent = activeLim;
      el.roadLimitCircle.classList.remove('empty');
    } else {
      el.roadLimitCircle.textContent = '--';
      el.roadLimitCircle.classList.add('empty');
    }
  }

  async function lookupOsmRoadLimit(pos, force = false) {
    if (!state.settings.roadSpeedLimit) return;
    const levelBucket = getEffectiveRoadLevel() === 'elevated' ? 'elevated' : 'surface';
    const cacheKey = `${pos.lat.toFixed(3)}_${pos.lng.toFixed(3)}_${levelBucket}`;

    if (state.osmCache.has(cacheKey)) {
      const cached = state.osmCache.get(cacheKey);
      state.roadName = cached.roadName;
      state.roadSpeedLimit = cached.speedLimit;
      renderRoadLimitUI();
      return;
    }

    const now = Date.now();
    const last = state.osmLastQuery;
    if (!force) {
      if (last.inFlight) return;
      const levelChanged = last.level && last.level !== levelBucket;
      if (!levelChanged) {
        if (now - last.time < 12000) return;
        if (last.lat !== null && haversineMeters(last.lat, last.lng, pos.lat, pos.lng) < 150) return;
      }
    }

    last.inFlight = true;
    last.time = now;
    last.lat = pos.lat;
    last.lng = pos.lng;
    last.level = levelBucket;

    const query = `[out:json][timeout:6];way(around:35,${pos.lat.toFixed(6)},${pos.lng.toFixed(6)})["highway"];out tags;`;
    const endpoints = ['https://overpass-api.de/api/interpreter', 'https://overpass.kumi.systems/api/interpreter'];
    try {
      for (const ep of endpoints) {
        try {
          const ctrl = new AbortController();
          const tid = setTimeout(() => ctrl.abort(), 6500);
          const res = await fetch(ep, {
            method: 'POST',
            headers: { 'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8', Accept: 'application/json' },
            body: 'data=' + encodeURIComponent(query),
            signal: ctrl.signal
          });
          clearTimeout(tid);
          if (!res.ok) continue;
          const data = await res.json();
          const preferElev = levelBucket === 'elevated';
          let bestScore = -9999;
          let best = null;
          for (const elem of data.elements || []) {
            const t = elem.tags || {};
            if (!t.highway || OSM_EXCLUDED_HW.has(t.highway)) continue;
            const isBridge = t.bridge === 'yes' || t.bridge === 'viaduct';
            const layerVal = parseInt(t.layer || '0', 10) || 0;
            const isElevWay = isBridge || layerVal >= 1 || t.highway === 'motorway' || t.highway === 'trunk';
            const lim = parseOsmMaxspeed(t.maxspeed);
            const rName = t.name || t.ref || null;
            let score = 0;
            if (preferElev) {
              if (isElevWay) score += 50;
              if (t.highway === 'motorway' || t.highway === 'trunk') score += 25;
              if (t.highway.endsWith('_link')) score -= 12;
            } else {
              if (!isElevWay) score += 50;
              if (['primary', 'secondary', 'tertiary'].includes(t.highway)) score += 18;
              if (t.highway === 'motorway' || t.highway === 'trunk') score -= 25;
            }
            if (lim) score += 22;
            if (rName) score += 10;
            if (score > bestScore) {
              bestScore = score;
              best = { roadName: rName, speedLimit: lim };
            }
          }
          if (best) {
            if (state.osmCache.size > 300) state.osmCache.clear();
            state.osmCache.set(cacheKey, best);
            state.roadName = best.roadName;
            state.roadSpeedLimit = best.speedLimit;
            renderRoadLimitUI();
          }
          break;
        } catch (_) {}
      }
    } finally {
      last.inFlight = false;
    }
  }

  function updateRoadLevelBadge() {
    const eff = getEffectiveRoadLevel();
    const effText = eff === 'elevated' ? '高架' : '平面';
    el.effectiveLevelPill.classList.remove('auto', 'elevated', 'surface');

    if (state.roadMode === 'auto') {
      el.effectiveLevelPill.classList.add('auto');
      el.effectiveLevelPill.textContent = `自動｜${effText}`;
    } else if (state.roadMode === 'elevated') {
      el.effectiveLevelPill.classList.add('elevated');
      el.effectiveLevelPill.textContent = '手動｜高架';
    } else {
      el.effectiveLevelPill.classList.add('surface');
      el.effectiveLevelPill.textContent = '手動｜平面';
    }
  }

  function shouldIncludeCameraForRoadLevel(cam, pos) {
    const camLvl = cam.roadLevel || 'surface';
    const eff = getEffectiveRoadLevel();

    // 交流道／匝道在高架與平面皆保留提醒，防止上下交流道漏報
    if (camLvl === 'ramp') return true;

    if (eff === 'elevated') {
      // 在高架／國道上：只提醒高架、隧道、或速限 >= 70 的點位，濾掉平面紅燈與市區科技執法
      if (camLvl === 'elevated' || camLvl === 'tunnel') return true;
      if (cam.speedLimit && cam.speedLimit >= 70 && cam.type !== 'red_light') return true;
      return false;
    } else {
      // 在平面道路：若使用者「手動強制平面」，濾掉明確標為 elevated 的高架測速
      if (state.roadMode === 'surface' && camLvl === 'elevated') return false;
      // 自動平面模式：若 GPS 高度精度夠高且高度差 > 18m，過濾不同層高架
      if (
        state.roadMode === 'auto' &&
        camLvl === 'elevated' &&
        pos.altitude !== null &&
        pos.altitudeAccuracy !== null &&
        pos.altitudeAccuracy <= 15 &&
        cam.altitude !== null &&
        Math.abs(pos.altitude - cam.altitude) >= 16
      ) {
        return false;
      }
      // 自動平面且時速低於 60 時，忽略國道速限 >= 90 的上方高架鏡頭
      if (state.roadMode === 'auto' && camLvl === 'elevated' && pos.speedKmh < 60 && cam.speedLimit && cam.speedLimit >= 90) {
        return false;
      }
      return true;
    }
  }

  // ==================== 核心雷達偵測引擎 ====================
  function getDynamicAlertDistance(speedKmh) {
    let base = 300;
    if (speedKmh >= 95) base = 1000;
    else if (speedKmh >= 75) base = 750;
    else if (speedKmh >= 50) base = 500;
    return Math.round(base * state.settings.distMult);
  }

  function evaluateAlerts(pos) {
    const alertRadius = getDynamicAlertDistance(pos.speedKmh);
    el.speedSubHint.textContent = `預警距離 ${alertRadius}m`;

    const candidates = queryNearbyCameras(pos.lat, pos.lng);
    let best = null;
    let bestDist = Infinity;
    let nearestAny = null;
    let nearestAnyDist = Infinity;

    for (const cam of candidates) {
      if (cam.type === 'parking_tech' && !state.settings.parkingTech) continue;
      if (cam.type === 'mobile_laser' && !state.settings.mobileLaser) continue;

      const dist = haversineMeters(pos.lat, pos.lng, cam.lat, cam.lng);

      // 離太遠的點位清除已播報狀態
      if (dist > alertRadius + 350 && state.spokenStage.has(cam.id)) {
        state.spokenStage.delete(cam.id);
      }

      if (dist > alertRadius + 150) continue;
      if (!shouldIncludeCameraForRoadLevel(cam, pos)) continue;

      // 方向判斷（車輛移動中 >= 10 km/h 且有航向角時啟用）
      if (pos.speedKmh >= 10 && pos.heading !== null && !Number.isNaN(pos.heading)) {
        // 1. 鏡頭必須在「前方」（允許 ±55° 扇形，或極近距離 45m 內）
        const toCam = bearingDeg(pos.lat, pos.lng, cam.lat, cam.lng);
        const aheadAngle = angleDiff(pos.heading, toCam);
        if (dist > 45 && aheadAngle > 58) continue;

        // 2. 過濾對向拍攝鏡頭
        if (cam.bearings && cam.bearings.length > 0) {
          const matchesDir = cam.bearings.some((b) => angleDiff(pos.heading, b) <= 52);
          if (!matchesDir) continue;
        }
      }

      if (dist < nearestAnyDist) {
        nearestAnyDist = dist;
        nearestAny = cam;
      }

      if (dist <= alertRadius && dist < bestDist) {
        bestDist = dist;
        best = cam;
      }

      // 區間測速起點進入偵測
      if (cam.type === 'section_speed' && cam.endLat && cam.endLng && dist <= 70 && !state.sectionTrack) {
        startSectionTracking(cam);
      }
    }

    // 更新區間測速狀態
    if (state.sectionTrack) {
      updateSectionTracking(pos);
    }

    if (best) {
      renderActiveAlert(best, bestDist, alertRadius, pos.speedKmh);
      triggerAudioAlert(best, bestDist, pos.speedKmh);
    } else {
      state.activeAlertCam = null;
      renderStandby(nearestAny, nearestAnyDist);
    }
    renderRoadLimitUI();
  }

  function isOverspeed(cam, speedKmh) {
    if (!cam.speedLimit) return false;
    return speedKmh > cam.speedLimit + state.settings.tolerance;
  }

  function triggerAudioAlert(cam, distM, speedKmh) {
    const over = isOverspeed(cam, speedKmh);
    const prevStage = state.spokenStage.get(cam.id) || 0;

    if (prevStage === 0) {
      state.spokenStage.set(cam.id, over ? 2 : 1);
      if (over) {
        playTone('danger');
        speak(buildAnnouncement(cam, distM, true), true);
      } else {
        playTone('soft');
        if (!state.settings.quietUnderLimit || cam.type === 'tech_enforcement' || cam.type === 'red_light') {
          speak(buildAnnouncement(cam, distM, false), false);
        }
      }
    } else if (prevStage === 1 && over && distM <= 300) {
      // 原本沒超速，靠近時加速超速了 -> 立刻升級急促警報
      state.spokenStage.set(cam.id, 2);
      playTone('danger');
      speak(`注意超速，限速 ${cam.speedLimit}，請減速`, true);
    }
  }

  function buildAnnouncement(cam, distM, over) {
    const roundedDist = Math.max(50, Math.round(distM / 50) * 50);
    const typeName = TYPE_LABELS[cam.type] || '測速照相';
    let msg;
    if (cam.type === 'mobile_laser') {
      msg =
        (cam.roadLevel || 'surface') === 'elevated'
          ? `前方 ${roundedDist} 公尺，常有移動式雷射測速，請注意避車彎與天橋`
          : `前方 ${roundedDist} 公尺，常有移動式測速照相，請注意路邊三腳架`;
    } else {
      msg = `前方 ${roundedDist} 公尺，${typeName}`;
      if (cam.type === 'tech_enforcement' && cam.items && cam.items.length > 0) {
        const topItems = cam.items.slice(0, 2).join('、');
        msg += `，注意${topItems}`;
      }
    }
    if (cam.speedLimit) {
      msg += `，限速 ${cam.speedLimit}`;
    }
    if (over) {
      msg += '，目前超速請減速';
    }
    return msg;
  }

  // ==================== 區間測速平均車速計算 ====================
  function startSectionTracking(cam) {
    const totalDist = haversineMeters(cam.lat, cam.lng, cam.endLat, cam.endLng);
    if (totalDist < 200) return;
    state.sectionTrack = {
      cam,
      startTime: Date.now(),
      totalDist,
      traveledM: 0,
      lastLat: cam.lat,
      lastLng: cam.lng
    };
    el.sectionRoad.textContent = `${cam.address}（限速 ${cam.speedLimit || '--'}）`;
    el.sectionBanner.classList.remove('hidden');
    speak(`已進入區間測速路段，全長 ${(totalDist / 1000).toFixed(1)} 公里，限速 ${cam.speedLimit || ''}`, true);
  }

  function updateSectionTracking(pos) {
    const st = state.sectionTrack;
    if (!st) return;
    const step = haversineMeters(st.lastLat, st.lastLng, pos.lat, pos.lng);
    if (step < 500) st.traveledM += step;
    st.lastLat = pos.lat;
    st.lastLng = pos.lng;

    const elapsedSec = Math.max(1, (Date.now() - st.startTime) / 1000);
    const avgKmh = Math.round((st.traveledM / elapsedSec) * 3.6);
    const remM = Math.round(haversineMeters(pos.lat, pos.lng, st.cam.endLat, st.cam.endLng));

    el.sectionAvgSpeed.textContent = `${avgKmh}`;
    el.sectionAvgSpeed.style.color = st.cam.speedLimit && avgKmh > st.cam.speedLimit ? '#ef4444' : '#34d399';
    el.sectionRemDist.textContent = remM >= 1000 ? `${(remM / 1000).toFixed(1)}km` : `${remM}m`;

    if (remM <= 60) {
      speak('已通過區間測速終點', false);
      clearSectionTracking();
    }
  }

  function clearSectionTracking() {
    state.sectionTrack = null;
    el.sectionBanner.classList.add('hidden');
  }

  // ==================== 畫面渲染 ====================
  function renderLedBar(container, activeCount, primaryCls) {
    if (!container) return;
    let html = '';
    for (let idx = 9; idx >= 0; idx--) {
      const cls = idx < activeCount ? (idx >= 8 ? 'on-violet' : primaryCls) : '';
      html += `<span class="led-seg ${cls}"></span>`;
    }
    container.innerHTML = html;
  }

  function renderTelemetry(pos) {
    const spd = Math.max(0, Math.round(pos.speedKmh));
    el.speedValue.textContent = spd;

    // 更新左右側 EVA 即時 LED 光條（左：GPS 精準度，右：車速比例）
    const acc = pos.accuracy;
    let gpsBars = 6;
    if (acc && acc > 0) {
      gpsBars = acc <= 6 ? 10 : acc <= 10 ? 9 : acc <= 15 ? 8 : acc <= 22 ? 7 : acc <= 35 ? 5 : 3;
      el.ledGpsVal.textContent = `±${Math.round(acc)}m`;
    }
    renderLedBar(el.ledGpsStack, gpsBars, 'on-mint');

    const cap = state.roadSpeedLimit ? Math.max(60, state.roadSpeedLimit * 1.15) : 120;
    const spdBars = Math.round(Math.min(1, spd / cap) * 10);
    renderLedBar(el.ledSpdStack, spdBars, 'on-sky');
    el.ledSpdVal.textContent = `${spd}K`;

    if (pos.heading !== null && !Number.isNaN(pos.heading)) {
      el.headingText.textContent = `${Math.round(pos.heading)}° ${headingToCardinal(pos.heading)}`;
    } else {
      el.headingText.textContent = '--° --';
    }

    if (pos.altitude !== null && pos.altitude !== undefined && !Number.isNaN(pos.altitude)) {
      el.altText.textContent = `海拔 ${Math.round(pos.altitude)}m`;
    } else {
      el.altText.textContent = '海拔 --m';
    }

    updateRoadLevelBadge();
  }

  function renderActiveAlert(cam, distM, maxRadius, speedKmh) {
    state.activeAlertCam = cam;
    const over = isOverspeed(cam, speedKmh);

    el.alertStandbyView.classList.add('hidden');
    el.alertActiveView.classList.remove('hidden');

    el.alertCard.classList.remove('standby', 'alert-warn', 'alert-danger');
    el.alertCard.classList.add(over ? 'alert-danger' : 'alert-warn');

    el.app.classList.remove('state-approaching', 'state-overspeed');
    el.app.classList.add(over ? 'state-overspeed' : 'state-approaching');

    el.speedoRing.classList.remove('warn', 'danger');
    el.speedoRing.classList.add(over ? 'danger' : 'warn');

    // EVA 背景警戒（黃色慢閃）／警告（紅色快閃），切換時隱藏巡航背景
    el.evaCruiseBackdrop.classList.add('hidden');
    el.evaBackdrop.classList.remove('hidden', 'eva-danger');
    if (over) {
      el.evaBackdrop.classList.add('eva-danger');
      el.evaZhLeft.innerHTML = '<span>警</span><span>告</span>';
      el.evaZhRight.innerHTML = '<span>警</span><span>告</span>';
      el.evaTopEn.textContent = 'WARNING // OVERSPEED';
      el.evaBotEn.textContent = 'EMERGENCY // SLOW DOWN';
    } else {
      el.evaZhLeft.innerHTML = '<span>警</span><span>戒</span>';
      el.evaZhRight.innerHTML = '<span>警</span><span>戒</span>';
      el.evaTopEn.textContent = 'CAUTION // ENFORCEMENT';
      el.evaBotEn.textContent = 'ALERT // CAMERA AHEAD';
    }

    el.alertTypeBadge.textContent = TYPE_LABELS[cam.type] || '執法點';
    el.alertTypeBadge.className = `type-badge ${cam.type}`;

    const lvl = cam.roadLevel || 'surface';
    el.alertLevelBadge.textContent = LEVEL_LABELS[lvl] || '平面道路';
    el.alertLevelBadge.className = `road-pill ${lvl === 'elevated' ? 'elevated' : 'surface'}`;

    el.alertDirText.textContent = cam.direction || '雙向';

    if (cam.speedLimit) {
      el.alertSpeedSign.textContent = cam.speedLimit;
      el.alertSpeedSign.classList.remove('no-limit');
    } else {
      el.alertSpeedSign.textContent = '科技';
      el.alertSpeedSign.classList.add('no-limit');
    }

    el.alertDistNum.textContent = Math.max(0, Math.round(distM));
    el.alertOverTag.classList.toggle('hidden', !over);
    el.alertAddress.textContent = `${cam.city || ''}${cam.district || ''} ${cam.address || ''}`.trim();

    el.alertItems.innerHTML = '';
    (cam.items || []).slice(0, 4).forEach((item) => {
      const span = document.createElement('span');
      span.className = 'item-chip';
      span.textContent = item;
      el.alertItems.appendChild(span);
    });

    const pct = Math.max(0, Math.min(100, ((maxRadius - distM) / maxRadius) * 100));
    el.alertDistBar.style.width = `${pct}%`;
  }

  function renderStandby(nearestCam, nearestDist) {
    el.alertActiveView.classList.add('hidden');
    el.alertStandbyView.classList.remove('hidden');
    el.alertCard.classList.remove('alert-warn', 'alert-danger');
    el.alertCard.classList.add('standby');
    el.app.classList.remove('state-approaching', 'state-overspeed');
    el.evaBackdrop.classList.add('hidden');
    el.evaBackdrop.classList.remove('eva-danger');
    el.evaCruiseBackdrop.classList.remove('hidden');
    el.speedoRing.classList.remove('warn', 'danger');
    if (state.settings.roadSpeedLimit && state.roadSpeedLimit && state.pos && state.pos.speedKmh > state.roadSpeedLimit + state.settings.tolerance) {
      el.speedoRing.classList.add('danger');
    }

    if (nearestCam && nearestDist < Infinity) {
      el.nextCamPreview.textContent = `前方 ${Math.round(nearestDist)}m：${nearestCam.address}（${TYPE_LABELS[nearestCam.type] || '測速'}）`;
    } else if (state.monitoring || state.sim.active) {
      el.nextCamPreview.textContent = '目前前方偵測範圍內無執法點位';
    }
  }

  // ==================== 真實 GPS 監控與 Wake Lock ====================
  async function requestWakeLock() {
    try {
      if ('wakeLock' in navigator) {
        state.wakeLock = await navigator.wakeLock.request('screen');
      }
    } catch (_) {}
  }

  function releaseWakeLock() {
    try {
      if (state.wakeLock) {
        state.wakeLock.release();
        state.wakeLock = null;
      }
    } catch (_) {}
  }

  function startGPSMonitoring() {
    if (state.sim.active) stopSimulator();
    unlockAudio();
    requestWakeLock();

    if (!('geolocation' in navigator)) {
      showToast('此瀏覽器不支援 GPS 定位');
      return;
    }

    state.monitoring = true;
    el.btnToggleMonitor.classList.add('running');
    el.monitorBtnLabel.textContent = '停止監控';
    el.gpsDot.className = 'status-dot active';
    el.gpsStatus.textContent = 'GPS 定位中...';
    playTone('click');
    speak('車速監控已啟動', false);

    state.watchId = navigator.geolocation.watchPosition(
      (geo) => {
        const c = geo.coords;
        let speedKmh = c.speed !== null && c.speed >= 0 ? c.speed * 3.6 : 0;
        let heading = c.heading;

        // 若裝置未回傳 speed/heading，以前後座標推算
        if (state.prevPos && geo.timestamp > state.prevPos.timestamp) {
          const dtSec = (geo.timestamp - state.prevPos.timestamp) / 1000;
          const distM = haversineMeters(state.prevPos.lat, state.prevPos.lng, c.latitude, c.longitude);
          if (c.speed === null && dtSec > 0.5 && distM > 3) {
            speedKmh = (distM / dtSec) * 3.6;
          }
          if ((heading === null || Number.isNaN(heading)) && distM > 5) {
            heading = bearingDeg(state.prevPos.lat, state.prevPos.lng, c.latitude, c.longitude);
          }
        }

        // 過濾極低速飄移雜訊
        if (speedKmh < 3) speedKmh = 0;

        const pos = {
          lat: c.latitude,
          lng: c.longitude,
          speedKmh,
          heading,
          altitude: c.altitude,
          altitudeAccuracy: c.altitudeAccuracy,
          accuracy: c.accuracy,
          timestamp: geo.timestamp
        };

        state.prevPos = state.pos;
        state.pos = pos;
        el.gpsStatus.textContent = `GPS 精準度 ±${Math.round(c.accuracy || 0)}m`;

        updateAutoRoadLevel(pos, state.prevPos);
        renderTelemetry(pos);
        evaluateAlerts(pos);
        lookupOsmRoadLimit(pos, false);
      },
      (err) => {
        el.gpsDot.className = 'status-dot error';
        const msg =
          err.code === 1
            ? '請允許瀏覽器使用定位權限（且須為 HTTPS 網址）'
            : err.code === 2
              ? '目前收不到 GPS 訊號'
              : '定位逾時，重試中...';
        el.gpsStatus.textContent = msg;
        showToast(msg);
      },
      {
        enableHighAccuracy: true,
        maximumAge: 1000,
        timeout: 15000
      }
    );
  }

  function stopGPSMonitoring() {
    if (state.watchId !== null) {
      navigator.geolocation.clearWatch(state.watchId);
      state.watchId = null;
    }
    state.monitoring = false;
    releaseWakeLock();
    el.btnToggleMonitor.classList.remove('running');
    el.monitorBtnLabel.textContent = '開始監控';
    el.gpsDot.className = 'status-dot idle';
    el.gpsStatus.textContent = '待機中';
    el.speedValue.textContent = '0';
    renderStandby(null, Infinity);
    showToast('已停止監控');
  }

  // ==================== 內建真實點位路線模擬器 ====================
  function buildSimRoute(scenario) {
    const cams = state.cameras;
    if (!cams.length) return null;

    if (scenario === 'elevated_vs_surface') {
      // 尋找一支在台北／新北高架或快速道路旁、附近 500m 也有平面鏡頭的真實點位
      const elevatedPool = cams.filter(
        (c) => c.roadLevel === 'elevated' && /臺北市|新北市|桃園市/.test(c.city) && c.bearings && c.bearings.length > 0
      );
      let chosen = elevatedPool[0];
      for (const ec of elevatedPool) {
        const nearbySurface = cams.find(
          (sc) => sc.roadLevel === 'surface' && haversineMeters(ec.lat, ec.lng, sc.lat, sc.lng) < 450
        );
        if (nearbySurface) {
          chosen = ec;
          break;
        }
      }
      if (!chosen) return null;
      const travelDir = chosen.bearings[0];
      const backDir = (travelDir + 180) % 360;
      const startPt = offsetPoint(chosen.lat, chosen.lng, 1100, backDir);
      const endPt = offsetPoint(chosen.lat, chosen.lng, 400, travelDir);
      return {
        name: `高架/平面混測：${chosen.city} ${chosen.address}`,
        speedKmh: 65,
        altitudeM: (chosen.altitude || 20),
        waypoints: [startPt, { lat: chosen.lat, lng: chosen.lng }, endPt]
      };
    }

    if (scenario === 'freeway') {
      const fw = cams.find((c) => /國道一號/.test(c.city) && c.bearings && c.bearings.length > 0 && c.speedLimit >= 100);
      if (!fw) return null;
      const travelDir = fw.bearings[0];
      const backDir = (travelDir + 180) % 360;
      return {
        name: `國道高速模擬：${fw.address}`,
        speedKmh: 115,
        altitudeM: fw.altitude || 45,
        waypoints: [
          offsetPoint(fw.lat, fw.lng, 1450, backDir),
          { lat: fw.lat, lng: fw.lng },
          offsetPoint(fw.lat, fw.lng, 450, travelDir)
        ]
      };
    }

    if (scenario === 'city_tech') {
      const techs = cams.filter(
        (c) => c.type === 'tech_enforcement' && c.city === '臺北市' && c.items && c.items.length > 0
      );
      const first = techs[0] || cams.find((c) => c.type === 'tech_enforcement');
      if (!first) return null;
      const travelDir = first.bearings && first.bearings.length > 0 ? first.bearings[0] : 0;
      const backDir = (travelDir + 180) % 360;
      // 串聯第二支 1.5km 內的科技執法點
      const second = techs.find((c) => c.id !== first.id && haversineMeters(first.lat, first.lng, c.lat, c.lng) < 2500);
      const wps = [offsetPoint(first.lat, first.lng, 700, backDir), { lat: first.lat, lng: first.lng }];
      if (second) wps.push({ lat: second.lat, lng: second.lng });
      else wps.push(offsetPoint(first.lat, first.lng, 300, travelDir));

      return {
        name: `市區科技執法：${first.address}`,
        speedKmh: 55,
        altitudeM: first.altitude || 12,
        waypoints: wps
      };
    }

    return null;
  }

  function startSimulator(scenario) {
    if (state.monitoring) stopGPSMonitoring();
    unlockAudio();
    closeDrawer();

    const route = buildSimRoute(scenario);
    if (!route) {
      showToast('找不到合適的模擬點位');
      return;
    }

    state.spokenStage.clear();
    state.sim.active = true;
    state.sim.routeName = route.name;
    state.sim.waypoints = route.waypoints;
    state.sim.segIdx = 0;
    state.sim.segProgressM = 0;
    state.sim.speedKmh = route.speedKmh;
    state.sim.altitudeM = route.altitudeM;

    el.simRouteLabel.textContent = route.name;
    el.simSpeedSlider.value = route.speedKmh;
    el.simSpeedReadout.textContent = route.speedKmh;
    el.simBar.classList.remove('hidden');
    el.gpsDot.className = 'status-dot sim';
    el.gpsStatus.textContent = '模擬行車中';

    showToast('模擬行車啟動！可點右側「高架／平面」即時切換測試');
    playTone('click');

    if (state.sim.timer) clearInterval(state.sim.timer);
    state.sim.timer = setInterval(tickSimulator, 400);
    tickSimulator();
  }

  function tickSimulator() {
    const sim = state.sim;
    if (!sim.active || sim.segIdx >= sim.waypoints.length - 1) {
      // 循環播放方便重複測試
      sim.segIdx = 0;
      sim.segProgressM = 0;
      state.spokenStage.clear();
      showToast('模擬路線已重頭循環');
    }

    const p1 = sim.waypoints[sim.segIdx];
    const p2 = sim.waypoints[sim.segIdx + 1];
    const segLen = Math.max(1, haversineMeters(p1.lat, p1.lng, p2.lat, p2.lng));
    const heading = bearingDeg(p1.lat, p1.lng, p2.lat, p2.lng);

    const stepM = (sim.speedKmh / 3.6) * 0.4;
    sim.segProgressM += stepM;

    while (sim.segProgressM >= segLen && sim.segIdx < sim.waypoints.length - 1) {
      sim.segProgressM -= segLen;
      sim.segIdx++;
      if (sim.segIdx >= sim.waypoints.length - 1) return;
    }

    const cur1 = sim.waypoints[sim.segIdx];
    const cur2 = sim.waypoints[sim.segIdx + 1];
    const curHeading = bearingDeg(cur1.lat, cur1.lng, cur2.lat, cur2.lng);
    const curPt = offsetPoint(cur1.lat, cur1.lng, sim.segProgressM, curHeading);

    const pos = {
      lat: curPt.lat,
      lng: curPt.lng,
      speedKmh: sim.speedKmh,
      heading: curHeading,
      altitude: sim.altitudeM,
      altitudeAccuracy: 6,
      accuracy: 4,
      timestamp: Date.now()
    };

    const oldPos = state.pos;
    state.pos = pos;
    updateAutoRoadLevel(pos, oldPos);
    renderTelemetry(pos);
    evaluateAlerts(pos);
    lookupOsmRoadLimit(pos, false);
  }

  function stopSimulator() {
    if (state.sim.timer) {
      clearInterval(state.sim.timer);
      state.sim.timer = null;
    }
    state.sim.active = false;
    el.simBar.classList.add('hidden');
    el.gpsDot.className = 'status-dot idle';
    el.gpsStatus.textContent = '待機中';
    el.speedValue.textContent = '0';
    renderStandby(null, Infinity);
    showToast('已停止模擬');
  }

  // ==================== 個人化標記與誤報忽略 ====================
  function markCurrentLocation() {
    unlockAudio();
    if (!state.pos) {
      showToast('請先啟動監控或模擬測試取得座標');
      return;
    }
    const lvl = getEffectiveRoadLevel();
    const isLaser = window.confirm('要標記為「⚡ 移動／雷射測速熱點（紅斑馬／三腳架）」嗎？\n\n按「確定」= 移動／雷射熱點\n按「取消」= 一般固定測速點');
    const limitGuess = state.roadSpeedLimit || (lvl === 'elevated' ? 100 : 50);
    const hdg = state.pos.heading !== null && !Number.isNaN(state.pos.heading) ? [Math.round(state.pos.heading)] : [];

    const newCam = {
      id: `custom_${Date.now()}`,
      enabled: true,
      type: isLaser ? 'mobile_laser' : 'speed',
      roadLevel: lvl,
      city: isLaser ? '雷射熱點' : '個人標記',
      district: '',
      address: `${isLaser ? '雷射／移動熱點' : '自訂點位'} (${state.roadName || `${state.pos.lat.toFixed(5)}, ${state.pos.lng.toFixed(5)}`})`,
      lat: Number(state.pos.lat.toFixed(6)),
      lng: Number(state.pos.lng.toFixed(6)),
      groundElevation: state.pos.altitude !== null ? Math.round(state.pos.altitude) : null,
      altitude: state.pos.altitude !== null ? Math.round(state.pos.altitude) : null,
      direction: hdg.length ? `${headingToCardinal(hdg[0])}向` : '雙向',
      bearings: hdg,
      speedLimit: limitGuess,
      items: [isLaser ? '移動／雷射測速熱點' : '個人標記測速']
    };

    state.overrides.customCameras.push(newCam);
    saveJSON(STORAGE_KEY_OVERRIDES, state.overrides);
    buildSpatialIndex();
    playTone('click');
    showToast(`已標記${isLaser ? '雷射／移動熱點' : '自訂測速點'}（${lvl === 'elevated' ? '高架' : '平面'} / 速限 ${limitGuess}）`);
    speak(isLaser ? '已標記移動雷射測速熱點' : '已標記自訂執法點', false);
  }

  function ignoreActiveCamera() {
    const cam = state.activeAlertCam;
    if (!cam) return;
    if (!state.overrides.ignoredIds.includes(cam.id)) {
      state.overrides.ignoredIds.push(cam.id);
      saveJSON(STORAGE_KEY_OVERRIDES, state.overrides);
      buildSpatialIndex();
    }
    state.activeAlertCam = null;
    renderStandby(null, Infinity);
    playTone('click');
    showToast(`已永久忽略：${cam.address}`);
  }

  function exportOverrides() {
    const payload = {
      version: 2,
      exportedAt: new Date().toISOString(),
      ignoredIds: state.overrides.ignoredIds || [],
      cameraPatches: {},
      customCameras: state.overrides.customCameras || []
    };
    const blob = new Blob([JSON.stringify(payload, null, 2)], { type: 'application/json' });
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = 'my_overrides.json';
    a.click();
    URL.revokeObjectURL(a.href);
    showToast('已匯出 my_overrides.json，可放回專案 data/ 目錄');
  }

  // ==================== 抽屜、設定與工具函式 ====================
  function openDrawer(tab) {
    el.drawerBackdrop.classList.remove('hidden');
    el.drawer.classList.remove('hidden');
    el.simDrawerBody.classList.toggle('hidden', tab !== 'sim');
    el.settingsDrawerBody.classList.toggle('hidden', tab !== 'settings');
    el.drawerTitle.textContent = tab === 'sim' ? '模擬行車測試' : '設定與個人資料';
  }

  function closeDrawer() {
    el.drawerBackdrop.classList.add('hidden');
    el.drawer.classList.add('hidden');
  }

  let toastTimer = null;
  function showToast(msg) {
    el.toast.textContent = msg;
    el.toast.classList.remove('hidden');
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.toast.classList.add('hidden'), 2800);
  }

  function loadJSON(key, fallback) {
    try {
      const raw = localStorage.getItem(key);
      return raw ? { ...fallback, ...JSON.parse(raw) } : { ...fallback };
    } catch (_) {
      return { ...fallback };
    }
  }

  function saveJSON(key, obj) {
    try {
      localStorage.setItem(key, JSON.stringify(obj));
    } catch (_) {}
  }

  function updatePersonalStatsUI() {
    el.customCount.textContent = (state.overrides.customCameras || []).length;
    el.ignoredCount.textContent = (state.overrides.ignoredIds || []).length;
  }

  function syncSettingsToUI() {
    el.optVoice.checked = state.settings.voice;
    el.optQuietUnderLimit.checked = state.settings.quietUnderLimit;
    el.optMobileLaser.checked = state.settings.mobileLaser;
    el.optParkingTech.checked = state.settings.parkingTech;
    el.optAutoRevertMode.checked = state.settings.autoRevertMode;
    el.optRoadSpeedLimit.checked = state.settings.roadSpeedLimit;
    renderRoadLimitUI();
    el.optDistMult.value = state.settings.distMult;
    el.optDistMultVal.textContent = `${state.settings.distMult.toFixed(1)}x`;
    el.optTolerance.value = state.settings.tolerance;
    el.optToleranceVal.textContent = `+${state.settings.tolerance} km/h`;
    updatePersonalStatsUI();
  }

  function toggleRoadModeMenu() {
    const opening = el.roadModeMenu.classList.contains('hidden');
    el.roadModeMenu.classList.toggle('hidden', !opening);
    el.modeMenuBackdrop.classList.toggle('hidden', !opening);
  }

  function closeRoadModeMenu() {
    el.roadModeMenu.classList.add('hidden');
    el.modeMenuBackdrop.classList.add('hidden');
  }

  // ==================== 事件綁定與初始化 ====================
  function bindEvents() {
    // 右下角單一「自動」按鍵與選單
    el.btnModeTrigger.addEventListener('click', toggleRoadModeMenu);
    el.modeMenuBackdrop.addEventListener('click', closeRoadModeMenu);
    el.btnModeAuto.addEventListener('click', () => setRoadMode('auto', true));
    el.btnModeElevated.addEventListener('click', () => setRoadMode('elevated', true));
    el.btnModeSurface.addEventListener('click', () => setRoadMode('surface', true));

    // 底部主要按鈕
    el.btnToggleMonitor.addEventListener('click', () => {
      if (state.monitoring) stopGPSMonitoring();
      else startGPSMonitoring();
    });

    el.btnHud.addEventListener('click', () => {
      state.hudMode = !state.hudMode;
      el.app.classList.toggle('hud-mode', state.hudMode);
      el.btnHud.classList.toggle('active-toggle', state.hudMode);
      playTone('click');
      showToast(state.hudMode ? '已開啟 HUD 鏡像（請平放前擋風玻璃下）' : '已關閉 HUD 鏡像');
    });

    el.btnMarkCam.addEventListener('click', markCurrentLocation);
    el.btnIgnoreCam.addEventListener('click', ignoreActiveCamera);
    el.btnClearSection.addEventListener('click', clearSectionTracking);

    el.btnOpenSim.addEventListener('click', () => openDrawer('sim'));
    el.btnOpenSettings.addEventListener('click', () => openDrawer('settings'));
    el.btnCloseDrawer.addEventListener('click', closeDrawer);
    el.drawerBackdrop.addEventListener('click', closeDrawer);

    // 模擬路線按鈕與車速拉桿
    document.querySelectorAll('.sim-choice').forEach((btn) => {
      btn.addEventListener('click', () => startSimulator(btn.dataset.sim));
    });
    el.btnStopSim.addEventListener('click', stopSimulator);
    el.simSpeedSlider.addEventListener('input', (e) => {
      state.sim.speedKmh = Number(e.target.value);
      el.simSpeedReadout.textContent = state.sim.speedKmh;
    });
    el.btnTestVoice.addEventListener('click', () => {
      unlockAudio();
      playTone('danger');
      speak('語音測試正常。前方 400 公尺，科技執法，注意未依標線行駛與闖紅燈，限速 50。', true);
    });

    // 設定開關
    const saveSettings = () => saveJSON(STORAGE_KEY_SETTINGS, state.settings);
    el.optVoice.addEventListener('change', (e) => { state.settings.voice = e.target.checked; saveSettings(); });
    el.optQuietUnderLimit.addEventListener('change', (e) => { state.settings.quietUnderLimit = e.target.checked; saveSettings(); });
    el.optMobileLaser.addEventListener('change', (e) => { state.settings.mobileLaser = e.target.checked; saveSettings(); });
    el.optParkingTech.addEventListener('change', (e) => { state.settings.parkingTech = e.target.checked; saveSettings(); });
    el.optAutoRevertMode.addEventListener('change', (e) => { state.settings.autoRevertMode = e.target.checked; saveSettings(); });
    el.optRoadSpeedLimit.addEventListener('change', (e) => {
      state.settings.roadSpeedLimit = e.target.checked;
      saveSettings();
      renderRoadLimitUI();
    });
    el.optDistMult.addEventListener('input', (e) => {
      state.settings.distMult = Number(e.target.value);
      el.optDistMultVal.textContent = `${state.settings.distMult.toFixed(1)}x`;
      saveSettings();
    });
    el.optTolerance.addEventListener('input', (e) => {
      state.settings.tolerance = Number(e.target.value);
      el.optToleranceVal.textContent = `+${state.settings.tolerance} km/h`;
      saveSettings();
    });

    el.btnExportOverrides.addEventListener('click', exportOverrides);
    el.btnResetIgnored.addEventListener('click', () => {
      state.overrides.ignoredIds = [];
      saveJSON(STORAGE_KEY_OVERRIDES, state.overrides);
      buildSpatialIndex();
      showToast('已清除所有忽略點位');
    });

    // 切回前景時重新申請螢幕常亮
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState === 'visible' && state.monitoring) {
        requestWakeLock();
      }
    });
  }

  // 註冊 PWA 離線 Service Worker
  function registerSW() {
    if ('serviceWorker' in navigator && window.location.protocol !== 'file:') {
      navigator.serviceWorker.register('./sw.js').catch(() => {});
    }
  }

  // 啟動
  syncSettingsToUI();
  renderLedBar(el.ledGpsStack, 6, 'on-mint');
  renderLedBar(el.ledSpdStack, 0, 'on-sky');
  bindEvents();
  loadCameraDatabase();
  registerSW();
})();
