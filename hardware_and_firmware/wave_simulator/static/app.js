const clientId = `client-${Math.random().toString(36).slice(2)}-${Date.now()}`;
const DETAIL_STORAGE_KEY = 'wave-dashboard-sensor-detail-visible';
const WAVE_FILE_TYPE = 'wave-simulator-wave-motion-pid';

const els = {
  modeValue: document.getElementById('modeValue'),
  positionValue: document.getElementById('positionValue'),
  speedValue: document.getElementById('speedValue'),
  dutyValue: document.getElementById('dutyValue'),
  statusValue: document.getElementById('statusValue'),

  sensorDetailToggleBtn: document.getElementById('sensorDetailToggleBtn'),
  sensorDetailSection: document.getElementById('sensorDetailSection'),
  hallDetailNote: document.getElementById('hallDetailNote'),
  magPlotNote: document.getElementById('magPlotNote'),

  clearFaultBtn: document.getElementById('clearFaultBtn'),
  zeroHereBtn: document.getElementById('zeroHereBtn'),
  killBtn: document.getElementById('killBtn'),

  upHoldBtn: document.getElementById('upHoldBtn'),
  downHoldBtn: document.getElementById('downHoldBtn'),

  manualUpDuty: document.getElementById('manualUpDuty'),
  manualDownDuty: document.getElementById('manualDownDuty'),
  manualApplyRamp: document.getElementById('manualApplyRamp'),
  rampToNeutral: document.getElementById('rampToNeutral'),
  neutralHoldValue: document.getElementById('neutralHoldValue'),
  neutralHoldDownBtn: document.getElementById('neutralHoldDownBtn'),
  neutralHoldZeroBtn: document.getElementById('neutralHoldZeroBtn'),
  neutralHoldUpBtn: document.getElementById('neutralHoldUpBtn'),

  waveAmplitude: document.getElementById('waveAmplitude'),
  wavePeriod: document.getElementById('wavePeriod'),
  waveKp: document.getElementById('waveKp'),
  waveKi: document.getElementById('waveKi'),
  waveKd: document.getElementById('waveKd'),
  waveGravityFf: document.getElementById('waveGravityFf'),
  waveVelocityFf: document.getElementById('waveVelocityFf'),
  waveMaxEffort: document.getElementById('waveMaxEffort'),

  upperLimit: document.getElementById('upperLimit'),
  lowerLimit: document.getElementById('lowerLimit'),
  appliedDirection: document.getElementById('appliedDirection'),
  waveTarget: document.getElementById('waveTarget'),
  heartbeatAge: document.getElementById('heartbeatAge'),
  simulationMode: document.getElementById('simulationMode'),
  magDirectionStatus: document.getElementById('magDirectionStatus'),

  startWaveBtn: document.getElementById('startWaveBtn'),
  stopWaveBtn: document.getElementById('stopWaveBtn'),
  waveSaveDefaultBtn: document.getElementById('waveSaveDefaultBtn'),
  waveSaveFileBtn: document.getElementById('waveSaveFileBtn'),
  waveLoadFileBtn: document.getElementById('waveLoadFileBtn'),
  waveLoadFileInput: document.getElementById('waveLoadFileInput'),

  // Experiment
  expStatus: document.getElementById('expStatus'),
  expRows: document.getElementById('expRows'),
  expElapsed: document.getElementById('expElapsed'),
  expGenSync: document.getElementById('expGenSync'),
  expRunId: document.getElementById('expRunId'),
  expGeneratorUrl: document.getElementById('expGeneratorUrl'),
  expStartBtn: document.getElementById('expStartBtn'),
  expStopBtn: document.getElementById('expStopBtn'),
  expSaveGeneratorUrlBtn: document.getElementById('expSaveGeneratorUrlBtn'),
  expPingBtn: document.getElementById('expPingBtn'),
  expLogList: document.getElementById('expLogList'),
  expCycles: document.getElementById('expCycles'),
  expTrigger: document.getElementById('expTrigger'),
  expProgress: document.getElementById('expProgress'),
  expProgressFill: document.getElementById('expProgressFill'),
  expProgressLabel: document.getElementById('expProgressLabel'),

  // Sweep
  sweepTargetPeriod: document.getElementById('sweepTargetPeriod'),
  sweepCyclesPerStep: document.getElementById('sweepCyclesPerStep'),
  sweepStepSize: document.getElementById('sweepStepSize'),
  sweepTrigger: document.getElementById('sweepTrigger'),
  sweepStatus: document.getElementById('sweepStatus'),
  sweepStep: document.getElementById('sweepStep'),
  sweepCycles: document.getElementById('sweepCycles'),
  sweepProgress: document.getElementById('sweepProgress'),
  sweepProgressFill: document.getElementById('sweepProgressFill'),
  sweepProgressLabel: document.getElementById('sweepProgressLabel'),
  sweepStartBtn: document.getElementById('sweepStartBtn'),
  sweepStopBtn: document.getElementById('sweepStopBtn'),

  positionPlot: document.getElementById('positionPlot'),
  speedPlot: document.getElementById('speedPlot'),
  hallPlot: document.getElementById('hallPlot'),
  magPlot: document.getElementById('magPlot'),
};

const state = {
  latest: null,
  holdDirection: null,
  holdTimer: null,
  holdLoopToken: 0,
  settingsDebounce: null,
  initializedInputs: false,
  showSensorDetails: localStorage.getItem(DETAIL_STORAGE_KEY) === '1',
  statusPollTimer: null,
  heartbeatPollTimer: null,
  statusInFlight: false,
  heartbeatInFlight: false,
  // Experiment
  expPollTimer: null,
  expInFlight: false,
  expActive: false,
  expLogListCache: null,
  generatorUrl: null,
  // Sweep
  sweepActive: false,
  sweepPollTimer: null,
  sweepInFlight: false,
};

function updateCompactMode() {
  const w = window.innerWidth || document.documentElement.clientWidth || 0;
  const h = window.innerHeight || document.documentElement.clientHeight || 0;
  document.body.classList.toggle('compact', w <= 1550 || h <= 980);
  document.body.classList.toggle('ultra-compact', w <= 1380 || h <= 900);
}

async function api(path, method = 'GET', body = null, timeoutMs = 8000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const res = await fetch(path, {
      method,
      headers: body ? { 'Content-Type': 'application/json' } : {},
      body: body ? JSON.stringify(body) : null,
      cache: 'no-store',
      signal: controller.signal,
    });
    if (!res.ok) {
      throw new Error(`HTTP ${res.status}`);
    }
    return await res.json();
  } catch (err) {
    if (err && err.name === 'AbortError') {
      throw new Error('request timed out');
    }
    throw err;
  } finally {
    clearTimeout(timer);
  }
}

function statusUrl() {
  return state.showSensorDetails ? '/api/status?detail=1' : '/api/status';
}

function scheduleStatusPoll(delayMs = 800) {
  clearTimeout(state.statusPollTimer);
  state.statusPollTimer = setTimeout(pollStatusLoop, delayMs);
}

function scheduleHeartbeatPoll(delayMs = 600) {
  clearTimeout(state.heartbeatPollTimer);
  state.heartbeatPollTimer = setTimeout(pollHeartbeatLoop, delayMs);
}

function numericValue(el) {
  const v = Number(el.value);
  return Number.isFinite(v) ? v : 0;
}

function clamp(value, min, max) {
  return Math.min(max, Math.max(min, value));
}

function effortToDuty(direction, effortPct) {
  const effort = clamp(effortPct, 0, 50);
  return direction === 'UP' ? 50 - effort : 50 + effort;
}

function dutyToEffort(dutyPct) {
  return Math.abs(Number(dutyPct) - 50);
}

function outputText(runtimeState, config) {
  const duty = Number(runtimeState.current_duty_pct);
  const effort = dutyToEffort(duty);
  const intent = runtimeState.applied_motion_intent;
  const idleHold = Number(config.idle_hold_effort_pct || 0);

  if (runtimeState.mode === 'IDLE' && Math.abs(idleHold) >= 0.05 && intent !== 'NONE') {
    const holdDir = idleHold > 0 ? 'Hold Up' : 'Hold Down';
    return `${holdDir} ${Math.abs(idleHold).toFixed(1)}% (${duty.toFixed(1)}% duty)`;
  }
  if (intent === 'UP') return `Up ${effort.toFixed(1)}% effort (${duty.toFixed(1)}% duty)`;
  if (intent === 'DOWN') return `Down ${effort.toFixed(1)}% effort (${duty.toFixed(1)}% duty)`;
  return `Neutral (${duty.toFixed(1)}% duty)`;
}

function waveSettingsFromInputs() {
  return {
    wave_amplitude_m: numericValue(els.waveAmplitude),
    wave_period_s: numericValue(els.wavePeriod),
    wave_kp: numericValue(els.waveKp),
    wave_ki: numericValue(els.waveKi),
    wave_kd: numericValue(els.waveKd),
    wave_gravity_ff: numericValue(els.waveGravityFf),
    wave_velocity_ff: numericValue(els.waveVelocityFf),
    wave_max_effort_pct: numericValue(els.waveMaxEffort),
  };
}

function clampWaveSettings(settings) {
  return {
    wave_amplitude_m: clamp(Number(settings.wave_amplitude_m ?? 0.5), 0.01, 5),
    wave_period_s: clamp(Number(settings.wave_period_s ?? 4.0), 0.5, 60),
    wave_kp: clamp(Number(settings.wave_kp ?? 30), 0, 200),
    wave_ki: clamp(Number(settings.wave_ki ?? 8), 0, 100),
    wave_kd: clamp(Number(settings.wave_kd ?? 5), 0, 100),
    wave_gravity_ff: clamp(Number(settings.wave_gravity_ff ?? 0), -50, 50),
    wave_velocity_ff: clamp(Number(settings.wave_velocity_ff ?? 0), 0, 100),
    wave_max_effort_pct: clamp(Number(settings.wave_max_effort_pct ?? 40), 1, 50),
  };
}

function applyWaveSettingsToInputs(settings) {
  const s = clampWaveSettings(settings);
  els.waveAmplitude.value = s.wave_amplitude_m;
  els.wavePeriod.value = s.wave_period_s;
  els.waveKp.value = s.wave_kp;
  els.waveKi.value = s.wave_ki;
  els.waveKd.value = s.wave_kd;
  els.waveGravityFf.value = s.wave_gravity_ff;
  els.waveVelocityFf.value = s.wave_velocity_ff;
  els.waveMaxEffort.value = s.wave_max_effort_pct;
  return s;
}


function fileSafeNumberToken(value, digits = 2) {
  return Number(value).toFixed(digits).replace(/\./g, 'p');
}

function waveSettingsFilename(settings) {
  const s = clampWaveSettings(settings);
  const amplitude = Number(s.wave_amplitude_m).toString();
  const period = Number(s.wave_period_s).toString();
  return `A${amplitude}_T${period}.json`;
}

function triggerJsonDownload(filename, payload) {
  const blob = new Blob([JSON.stringify(payload, null, 2)], { type: 'application/json' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  URL.revokeObjectURL(url);
}

async function applyWaveSettingsToBackend(settings, successMessage = 'Wave Motion settings loaded.') {
  applyWaveSettingsToInputs(settings);
  clearTimeout(state.settingsDebounce);
  const data = await api('/api/config', 'POST', configPayloadFromInputs());
  renderStatus(data);
  els.statusValue.textContent = successMessage;
  els.statusValue.className = 'stat-status status-ok';
}

function parseWaveSettingsFileText(text) {
  const parsed = JSON.parse(text);
  const settings = parsed?.wave_settings ?? parsed?.wave_motion_pid ?? parsed;
  if (!settings || typeof settings !== 'object') {
    throw new Error('File does not contain Wave Motion settings.');
  }
  return clampWaveSettings(settings);
}

async function handleWaveSettingsFile(file) {
  if (!file) return;
  const text = await file.text();
  const settings = parseWaveSettingsFileText(text);
  await applyWaveSettingsToBackend(settings, `Loaded Wave Motion settings from ${file.name}`);
}

function configPayloadFromInputs() {
  return {
    manual_up_duty: effortToDuty('UP', numericValue(els.manualUpDuty)),
    manual_down_duty: effortToDuty('DOWN', numericValue(els.manualDownDuty)),
    manual_apply_ramp_pct_per_s: numericValue(els.manualApplyRamp),
    ramp_to_neutral_pct_per_s: numericValue(els.rampToNeutral),
    idle_hold_effort_pct: numericValue(els.neutralHoldValue),
    wave_amplitude_m: numericValue(els.waveAmplitude),
    wave_period_s: numericValue(els.wavePeriod),
    wave_kp: numericValue(els.waveKp),
    wave_ki: numericValue(els.waveKi),
    wave_kd: numericValue(els.waveKd),
    wave_gravity_ff: numericValue(els.waveGravityFf),
    wave_velocity_ff: numericValue(els.waveVelocityFf),
    wave_max_effort_pct: numericValue(els.waveMaxEffort),
    upper_soft_limit_m: numericValue(els.upperLimit),
    lower_soft_limit_m: numericValue(els.lowerLimit),
  };
}

function fillInputsFromConfig(cfg) {
  const mappings = {
    manualUpDuty: dutyToEffort(cfg.manual_up_duty),
    manualDownDuty: dutyToEffort(cfg.manual_down_duty),
    manualApplyRamp: cfg.manual_apply_ramp_pct_per_s,
    rampToNeutral: cfg.ramp_to_neutral_pct_per_s,
    neutralHoldValue: cfg.idle_hold_effort_pct,
    waveAmplitude: cfg.wave_amplitude_m,
    wavePeriod: cfg.wave_period_s,
    waveKp: cfg.wave_kp,
    waveKi: cfg.wave_ki,
    waveKd: cfg.wave_kd,
    waveGravityFf: cfg.wave_gravity_ff,
    waveVelocityFf: cfg.wave_velocity_ff,
    waveMaxEffort: cfg.wave_max_effort_pct,
    upperLimit: cfg.upper_soft_limit_m,
    lowerLimit: cfg.lower_soft_limit_m,
  };

  for (const [key, value] of Object.entries(mappings)) {
    const el = els[key];
    if (!el) continue;
    if (document.activeElement === el) continue;
    el.value = value;
  }
}

function drawEmptyPlot(svg, message, subMessage = '') {
  const width = 640;
  const height = Number(svg.getAttribute('viewBox')?.split(' ')[3] || 240);
  svg.innerHTML = `
    <rect x="0" y="0" width="${width}" height="${height}" fill="rgba(2,8,23,0.25)" rx="16" ry="16"></rect>
    <text x="${width / 2}" y="${height / 2 - (subMessage ? 10 : 0)}" fill="#cbd5e1" text-anchor="middle" font-size="14">${message}</text>
    ${subMessage ? `<text x="${width / 2}" y="${height / 2 + 14}" fill="#94a3b8" text-anchor="middle" font-size="11">${subMessage}</text>` : ''}
  `;
}

function drawPlot(svg, xs, ys, options = {}) {
  const width = 640;
  const height = Number(svg.getAttribute('viewBox')?.split(' ')[3] || 240);
  const pad = { l: 58, r: 16, t: 18, b: 30 };
  const innerW = width - pad.l - pad.r;
  const innerH = height - pad.t - pad.b;

  if (!xs.length || !ys.length || xs.length !== ys.length) {
    drawEmptyPlot(svg, options.emptyMessage || 'Waiting for data…');
    return;
  }

  const minX = xs[0];
  const maxX = xs[xs.length - 1] || (minX + 1);

  let minY = options.fixedMinY ?? Math.min(...ys);
  let maxY = options.fixedMaxY ?? Math.max(...ys);

  if (options.zeroLine != null) {
    minY = Math.min(minY, options.zeroLine);
    maxY = Math.max(maxY, options.zeroLine);
  }

  if (Math.abs(maxY - minY) < 1e-6) {
    maxY += 1;
    minY -= 1;
  }

  if (options.fixedMinY == null || options.fixedMaxY == null) {
    const padY = (maxY - minY) * 0.12;
    maxY += padY;
    minY -= padY;
  }

  const xDen = Math.max(1e-6, maxX - minX);
  const yDen = Math.max(1e-6, maxY - minY);
  const xScale = (x) => pad.l + ((x - minX) / xDen) * innerW;
  const yScale = (y) => pad.t + (1 - (y - minY) / yDen) * innerH;

  const linePoints = xs.map((x, i) => `${xScale(x).toFixed(2)},${yScale(ys[i]).toFixed(2)}`).join(' ');

  let grid = '';
  for (let i = 0; i < 5; i++) {
    const gy = pad.t + (innerH / 4) * i;
    const value = maxY - ((maxY - minY) / 4) * i;
    const yLabel = options.formatYTick ? options.formatYTick(value, i) : value.toFixed(2);
    grid += `<line x1="${pad.l}" y1="${gy}" x2="${width - pad.r}" y2="${gy}" stroke="rgba(148,163,184,0.12)" stroke-width="1" />`;
    grid += `<text x="${pad.l - 8}" y="${gy + 4}" fill="#94a3b8" text-anchor="end" font-size="11">${yLabel}</text>`;
  }
  for (let i = 0; i < 5; i++) {
    const gx = pad.l + (innerW / 4) * i;
    const value = minX + ((maxX - minX) / 4) * i;
    grid += `<line x1="${gx}" y1="${pad.t}" x2="${gx}" y2="${height - pad.b}" stroke="rgba(148,163,184,0.08)" stroke-width="1" />`;
    grid += `<text x="${gx}" y="${height - 8}" fill="#94a3b8" text-anchor="middle" font-size="11">${(value - maxX).toFixed(1)}s</text>`;
  }

  const zeroLine = options.zeroLine == null
    ? ''
    : `<line x1="${pad.l}" y1="${yScale(options.zeroLine)}" x2="${width - pad.r}" y2="${yScale(options.zeroLine)}" stroke="rgba(148,163,184,0.25)" stroke-dasharray="4 4" stroke-width="1"></line>`;

  svg.innerHTML = `
    <rect x="0" y="0" width="${width}" height="${height}" fill="rgba(2,8,23,0.22)" rx="16" ry="16"></rect>
    ${grid}
    ${zeroLine}
    <polyline fill="none" stroke="${options.color || '#38bdf8'}" stroke-width="${options.strokeWidth || 3}" stroke-linejoin="round" stroke-linecap="round" points="${linePoints}"></polyline>
    <text x="${pad.l}" y="12" fill="#cbd5e1" font-size="12">${options.yLabel || 'Value'}${options.unit ? ` (${options.unit})` : ''}</text>
  `;
}

function drawMultiSeriesPlot(svg, xs, seriesList, options = {}) {
  const width = 640;
  const height = Number(svg.getAttribute('viewBox')?.split(' ')[3] || 260);
  const pad = { l: 58, r: 16, t: 18, b: 30 };
  const innerW = width - pad.l - pad.r;
  const innerH = height - pad.t - pad.b;

  const validSeries = seriesList.filter((series) => Array.isArray(series.values) && series.values.length === xs.length);
  if (!xs.length || !validSeries.length) {
    drawEmptyPlot(svg, options.emptyMessage || 'Waiting for data…');
    return;
  }

  const allValues = validSeries.flatMap((series) => series.values);
  let minY = Math.min(...allValues);
  let maxY = Math.max(...allValues);
  if (options.zeroLine != null) {
    minY = Math.min(minY, options.zeroLine);
    maxY = Math.max(maxY, options.zeroLine);
  }
  if (Math.abs(maxY - minY) < 1e-6) {
    maxY += 1;
    minY -= 1;
  }
  const padY = (maxY - minY) * 0.12;
  maxY += padY;
  minY -= padY;

  const minX = xs[0];
  const maxX = xs[xs.length - 1] || (minX + 1);
  const xDen = Math.max(1e-6, maxX - minX);
  const yDen = Math.max(1e-6, maxY - minY);
  const xScale = (x) => pad.l + ((x - minX) / xDen) * innerW;
  const yScale = (y) => pad.t + (1 - (y - minY) / yDen) * innerH;

  let grid = '';
  for (let i = 0; i < 5; i++) {
    const gy = pad.t + (innerH / 4) * i;
    const value = maxY - ((maxY - minY) / 4) * i;
    grid += `<line x1="${pad.l}" y1="${gy}" x2="${width - pad.r}" y2="${gy}" stroke="rgba(148,163,184,0.12)" stroke-width="1" />`;
    grid += `<text x="${pad.l - 8}" y="${gy + 4}" fill="#94a3b8" text-anchor="end" font-size="11">${value.toFixed(1)}</text>`;
  }
  for (let i = 0; i < 5; i++) {
    const gx = pad.l + (innerW / 4) * i;
    const value = minX + ((maxX - minX) / 4) * i;
    grid += `<line x1="${gx}" y1="${pad.t}" x2="${gx}" y2="${height - pad.b}" stroke="rgba(148,163,184,0.08)" stroke-width="1" />`;
    grid += `<text x="${gx}" y="${height - 8}" fill="#94a3b8" text-anchor="middle" font-size="11">${(value - maxX).toFixed(1)}s</text>`;
  }

  const paths = validSeries.map((series) => {
    const points = xs.map((x, i) => `${xScale(x).toFixed(2)},${yScale(series.values[i]).toFixed(2)}`).join(' ');
    return `<polyline fill="none" stroke="${series.color}" stroke-width="2.4" stroke-linejoin="round" stroke-linecap="round" points="${points}"></polyline>`;
  }).join('');

  const legend = validSeries.map((series, index) => {
    const x = pad.l + 8 + index * 86;
    const y = height - 12;
    return `
      <line x1="${x}" y1="${y - 4}" x2="${x + 12}" y2="${y - 4}" stroke="${series.color}" stroke-width="3"></line>
      <text x="${x + 18}" y="${y}" fill="#cbd5e1" font-size="11">${series.label}</text>
    `;
  }).join('');

  const zeroLine = options.zeroLine == null
    ? ''
    : `<line x1="${pad.l}" y1="${yScale(options.zeroLine)}" x2="${width - pad.r}" y2="${yScale(options.zeroLine)}" stroke="rgba(148,163,184,0.25)" stroke-dasharray="4 4" stroke-width="1"></line>`;

  svg.innerHTML = `
    <rect x="0" y="0" width="${width}" height="${height}" fill="rgba(2,8,23,0.22)" rx="16" ry="16"></rect>
    ${grid}
    ${zeroLine}
    ${paths}
    <text x="${pad.l}" y="12" fill="#cbd5e1" font-size="12">${options.yLabel || 'Value'}${options.unit ? ` (${options.unit})` : ''}</text>
    ${legend}
  `;
}

function setSensorDetailsVisible(visible) {
  const changed = state.showSensorDetails !== visible;
  state.showSensorDetails = visible;
  els.sensorDetailSection.hidden = !visible;
  document.body.classList.toggle('details-open', visible);
  document.documentElement.classList.toggle('details-open', visible);
  els.sensorDetailToggleBtn.textContent = visible ? 'Hide Sensor Detail Plots' : 'Show Sensor Detail Plots';
  localStorage.setItem(DETAIL_STORAGE_KEY, visible ? '1' : '0');

  if (visible && state.latest?.meta?.detail_included) {
    renderDetailPlots(state.latest);
  }

  if (changed) {
    refreshStatus();
  }
}

function renderDetailPlots(data) {
  const meta = data.meta || {};
  const detail = data.detail || {};
  const hall = detail.hall || {};
  const mag = detail.mag || {};
  const detailWindow = Number(meta.detail_history_seconds || 0);

  els.hallDetailNote.textContent = detailWindow > 0
    ? `Raw Hall A/B states over the last ${detailWindow.toFixed(0)} s (one sensor per pole polarity)`
    : 'Raw Hall A/B state history';

  const hallT = hall.t || [];
  const hallA = hall.state_a || [];
  const hallB = hall.state_b || [];
  if (!hallT.length || (!hallA.length && !hallB.length)) {
    drawEmptyPlot(els.hallPlot, 'No Hall transitions captured yet');
  } else {
    // Render A and B slightly vertically offset so that the two pulse trains
    // stay visually distinguishable even when both sensors are inactive.
    const aDisplayed = hallA.map((v) => (v ? 1.05 : 0.05));
    const bDisplayed = hallB.map((v) => (v ? 0.95 : -0.05));
    drawMultiSeriesPlot(els.hallPlot, hallT, [
      { label: 'A (GPIO 21)', values: aDisplayed, color: '#818cf8' },
      { label: 'B (GPIO 20)', values: bDisplayed, color: '#f472b6' },
    ], {
      yLabel: 'Hall state',
      zeroLine: null,
      emptyMessage: 'No Hall transitions captured yet',
    });
  }

  const magStatus = String(meta.magnetometer_status || 'Unknown');
  els.magPlotNote.textContent = meta.magnetometer_available
    ? magStatus
    : `Magnetometer unavailable: ${magStatus}`;

  if (!meta.magnetometer_available) {
    drawEmptyPlot(els.magPlot, 'Magnetometer not available', magStatus);
    return;
  }

  drawMultiSeriesPlot(els.magPlot, mag.t || [], [
    { label: 'X', values: mag.x_ut || [], color: '#38bdf8' },
    { label: 'Y', values: mag.y_ut || [], color: '#f59e0b' },
    { label: 'Z', values: mag.z_ut || [], color: '#22c55e' },
  ], {
    yLabel: 'Magnetic field',
    unit: 'µT',
    zeroLine: 0,
    emptyMessage: 'Waiting for magnetometer samples…',
  });
}

function renderStatus(data) {
  state.latest = data;
  const s = data.state;
  const cfg = data.config;
  const meta = data.meta;

  els.modeValue.textContent = s.mode;
  els.positionValue.textContent = `${Number(s.displayed_position_m).toFixed(3)} m`;
  els.speedValue.textContent = `${Number(s.speed_mps).toFixed(3)} m/s`;
  els.dutyValue.textContent = outputText(s, cfg);
  els.appliedDirection.value = s.applied_motion_intent;
  els.waveTarget.value = s.active_wave_target_m == null ? '--' : `${Number(s.active_wave_target_m).toFixed(3)} (PID: ${Number(s.wave_pid_output || 0).toFixed(1)}%)`;
  els.heartbeatAge.value = Number(s.ui_heartbeat_age_s).toFixed(3);
  els.simulationMode.value = meta.simulation ? 'Yes' : 'No';
  if (els.magDirectionStatus) els.magDirectionStatus.value = meta.mag_direction_calibrated
    ? `OK rot=${meta.mag_rotation_sign > 0 ? '+' : '-'} ema=${meta.mag_cross_ema}`
    : `Cal ${meta.mag_calibration_samples || 0}/5 rot=${meta.mag_rotation_sign || 0} ema=${meta.mag_cross_ema || 0}`;

  const statusText = s.fault_latched ? `FAULT: ${s.fault_message}` : s.status_message;
  els.statusValue.textContent = statusText;
  els.statusValue.className = 'stat-status ' + (s.fault_latched ? 'status-fault' : (s.mode === 'IDLE' ? 'status-ok' : 'status-active'));

  fillInputsFromConfig(cfg);
  state.initializedInputs = true;

  // Position plot with wave reference overlay
  const hasWaveRef = data.history.wave_ref_m && data.history.wave_ref_m.some(v => v !== null);
  if (hasWaveRef) {
    // Replace nulls with the corresponding position for clean series
    const refSeries = data.history.wave_ref_m.map((v, i) => v != null ? v : data.history.position_m[i]);
    drawMultiSeriesPlot(els.positionPlot, data.history.t, [
      { label: 'Ref', values: refSeries, color: 'rgba(148,163,184,0.5)' },
      { label: 'Actual', values: data.history.position_m, color: '#38bdf8' },
    ], {
      yLabel: 'Position',
      unit: 'm',
      zeroLine: 0,
      emptyMessage: 'Waiting for data…',
    });
  } else {
    drawPlot(els.positionPlot, data.history.t, data.history.position_m, {
      color: '#38bdf8',
      unit: 'm',
      zeroLine: 0,
      yLabel: 'Position',
    });
  }

  drawPlot(els.speedPlot, data.history.t, data.history.speed_mps, {
    color: '#f59e0b',
    unit: 'm/s',
    zeroLine: 0,
    yLabel: 'Speed',
  });

  if (state.showSensorDetails) {
    renderDetailPlots(data);
  }
}

async function refreshStatus() {
  if (state.statusInFlight) return;
  state.statusInFlight = true;
  try {
    const data = await api(statusUrl());
    renderStatus(data);
  } catch (err) {
    els.statusValue.textContent = `Dashboard connection error: ${err.message}`;
    els.statusValue.className = 'stat-status status-fault';
  } finally {
    state.statusInFlight = false;
  }
}

async function sendHeartbeat() {
  if (state.heartbeatInFlight) return;
  state.heartbeatInFlight = true;
  try {
    await api('/api/heartbeat', 'POST', { client_id: clientId });
  } catch (_err) {
    // Leave the visible warning to refreshStatus.
  } finally {
    state.heartbeatInFlight = false;
  }
}

async function pollStatusLoop() {
  await refreshStatus();
  scheduleStatusPoll(800);
}

async function pollHeartbeatLoop() {
  await sendHeartbeat();
  scheduleHeartbeatPoll(600);
}

function setNeutralHoldValue(value) {
  const maxEffort = Number(state.latest?.meta?.idle_hold_max_effort_pct ?? 25);
  const bounded = clamp(Math.round(value), -maxEffort, maxEffort);
  els.neutralHoldValue.value = bounded;
}

async function saveNeutralHoldImmediately() {
  clearTimeout(state.settingsDebounce);
  try {
    const data = await api('/api/config', 'POST', configPayloadFromInputs());
    renderStatus(data);
  } catch (err) {
    els.statusValue.textContent = `Failed to save settings: ${err.message}`;
    els.statusValue.className = 'stat-status status-fault';
  }
}

function nudgeNeutralHold(delta) {
  const current = numericValue(els.neutralHoldValue);
  setNeutralHoldValue(current + delta);
  saveNeutralHoldImmediately();
}

function debounceSaveConfig() {
  clearTimeout(state.settingsDebounce);
  state.settingsDebounce = setTimeout(async () => {
    try {
      const data = await api('/api/config', 'POST', configPayloadFromInputs());
      renderStatus(data);
    } catch (err) {
      els.statusValue.textContent = `Failed to save settings: ${err.message}`;
      els.statusValue.className = 'stat-status status-fault';
    }
  }, 120);
}

function registerConfigInputs() {
  const sharedInputs = [
    els.manualUpDuty,
    els.manualDownDuty,
    els.manualApplyRamp,
    els.rampToNeutral,
    els.neutralHoldValue,
    els.upperLimit,
    els.lowerLimit,
  ];

  const waveInputs = [
    els.waveAmplitude,
    els.wavePeriod,
    els.waveKp,
    els.waveKi,
    els.waveKd,
    els.waveGravityFf,
    els.waveVelocityFf,
    els.waveMaxEffort,
  ];

  sharedInputs.forEach((el) => {
    el.addEventListener('input', debounceSaveConfig);
    el.addEventListener('change', debounceSaveConfig);
  });

  waveInputs.forEach((el) => {
    const onWaveChanged = () => {
      debounceSaveConfig();
    };
    el.addEventListener('input', onWaveChanged);
    el.addEventListener('change', onWaveChanged);
  });
}

function scheduleHeldMotionPulse(direction, token, delayMs = 250) {
  clearTimeout(state.holdTimer);
  state.holdTimer = setTimeout(async () => {
    if (state.holdDirection !== direction || state.holdLoopToken !== token) return;
    try {
      await api('/api/manual_hold', 'POST', { client_id: clientId, direction });
    } catch (_err) {
      // The status poll will surface any visible connection problem.
    } finally {
      if (state.holdDirection === direction && state.holdLoopToken === token) {
        scheduleHeldMotionPulse(direction, token, 250);
      }
    }
  }, delayMs);
}

function stopHeldMotion() {
  if (!state.holdDirection) return;
  clearTimeout(state.holdTimer);
  state.holdTimer = null;
  state.holdLoopToken += 1;
  const direction = state.holdDirection;
  state.holdDirection = null;
  els.upHoldBtn.classList.remove('active');
  els.downHoldBtn.classList.remove('active');
  api('/api/manual_stop', 'POST', { client_id: clientId, direction }).then(renderStatus).catch(() => {});
  // Resume status polling now that hold is released
  scheduleStatusPoll(200);
}

function startHeldMotion(direction) {
  if (state.holdDirection === direction) return;
  stopHeldMotion();
  state.holdDirection = direction;
  state.holdLoopToken += 1;
  const token = state.holdLoopToken;
  (direction === 'UP' ? els.upHoldBtn : els.downHoldBtn).classList.add('active');
  // Pause status polling during hold to free bandwidth for hold pulses
  clearTimeout(state.statusPollTimer);
  api('/api/manual_start', 'POST', { client_id: clientId, direction }).then(renderStatus).catch(() => {});
  scheduleHeldMotionPulse(direction, token, 250);
}

function bindHoldButton(button, direction) {
  const start = (e) => {
    e.preventDefault();
    startHeldMotion(direction);
  };
  const stop = (e) => {
    e.preventDefault();
    stopHeldMotion();
  };

  ['pointerdown', 'mousedown', 'touchstart'].forEach((evt) => button.addEventListener(evt, start, { passive: false }));
  ['pointerup', 'pointerleave', 'pointercancel', 'mouseup', 'touchend', 'touchcancel'].forEach((evt) => button.addEventListener(evt, stop, { passive: false }));
}

function bindButtons() {
  els.sensorDetailToggleBtn.addEventListener('click', () => setSensorDetailsVisible(!state.showSensorDetails));
  els.zeroHereBtn.addEventListener('click', async () => renderStatus(await api('/api/zero_here', 'POST')));
  els.clearFaultBtn.addEventListener('click', async () => renderStatus(await api('/api/clear_fault', 'POST')));
  els.killBtn.addEventListener('click', async () => {
    stopHeldMotion();
    renderStatus(await api('/api/kill', 'POST'));
  });
  els.startWaveBtn.addEventListener('click', async () => {
    stopHeldMotion();
    await api('/api/config', 'POST', configPayloadFromInputs());
    renderStatus(await api('/api/start_wave', 'POST', { client_id: clientId }));
  });
  els.stopWaveBtn.addEventListener('click', async () => renderStatus(await api('/api/stop_wave', 'POST', { client_id: clientId })));
  els.waveSaveDefaultBtn.addEventListener('click', async () => {
    try {
      const data = await api('/api/config', 'POST', configPayloadFromInputs());
      renderStatus(data);
      els.statusValue.textContent = 'Wave Motion settings saved on the Raspberry Pi.';
      els.statusValue.className = 'stat-status status-ok';
    } catch (err) {
      els.statusValue.textContent = `Failed to save Wave Motion settings on the Raspberry Pi: ${err.message}`;
      els.statusValue.className = 'stat-status status-fault';
    }
  });
  els.waveSaveFileBtn.addEventListener('click', () => {
    const payload = {
      type: WAVE_FILE_TYPE,
      version: 1,
      saved_at: new Date().toISOString(),
      wave_settings: clampWaveSettings(waveSettingsFromInputs()),
    };
    triggerJsonDownload(waveSettingsFilename(payload.wave_settings), payload);
    els.statusValue.textContent = 'Wave Motion settings exported to a JSON file.';
    els.statusValue.className = 'stat-status status-ok';
  });
  els.waveLoadFileBtn.addEventListener('click', () => els.waveLoadFileInput.click());
  els.waveLoadFileInput.addEventListener('change', async (event) => {
    const [file] = event.target.files || [];
    try {
      await handleWaveSettingsFile(file);
    } catch (err) {
      els.statusValue.textContent = `Failed to load Wave Motion file: ${err.message}`;
      els.statusValue.className = 'stat-status status-fault';
    } finally {
      event.target.value = '';
    }
  });

  bindHoldButton(els.upHoldBtn, 'UP');
  bindHoldButton(els.downHoldBtn, 'DOWN');

  els.neutralHoldDownBtn.addEventListener('click', () => nudgeNeutralHold(-1));
  els.neutralHoldZeroBtn.addEventListener('click', () => {
    setNeutralHoldValue(0);
    saveNeutralHoldImmediately();
  });
  els.neutralHoldUpBtn.addEventListener('click', () => nudgeNeutralHold(1));

  window.addEventListener('blur', stopHeldMotion);
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) stopHeldMotion();
  });

  window.addEventListener('beforeunload', () => {
    navigator.sendBeacon('/api/manual_stop', JSON.stringify({ client_id: clientId }));
  });
}

function bindKeyboard() {
  document.addEventListener('keydown', (e) => {
    if (e.repeat) return;
    if (document.activeElement && ['INPUT', 'TEXTAREA'].includes(document.activeElement.tagName)) return;

    if (e.key === 'ArrowUp') {
      startHeldMotion('UP');
      e.preventDefault();
    } else if (e.key === 'ArrowDown') {
      startHeldMotion('DOWN');
      e.preventDefault();
    } else if (e.key === ' ' || e.code === 'Space') {
      stopHeldMotion();
      e.preventDefault();
    } else if (e.key.toLowerCase() === 'k') {
      stopHeldMotion();
      api('/api/kill', 'POST').then(renderStatus).catch(() => {});
    }
  });

  document.addEventListener('keyup', (e) => {
    if (e.key === 'ArrowUp') {
      if (state.holdDirection === 'UP') stopHeldMotion();
    } else if (e.key === 'ArrowDown') {
      if (state.holdDirection === 'DOWN') stopHeldMotion();
    }
  });
}

// ============================================================
// Experiment logging integration
// ============================================================

function formatFileSize(bytes) {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

async function saveGeneratorUrl(showSuccessMessage = true) {
  const value = (els.expGeneratorUrl.value || '').trim();
  if (!value) {
    els.statusValue.textContent = 'Generator URL cannot be empty.';
    els.statusValue.className = 'stat-status status-fault';
    throw new Error('Generator URL cannot be empty');
  }

  const data = await api('/api/generator/config', 'POST', { generator_url: value });
  state.generatorUrl = data.generator_url || value;
  els.expGeneratorUrl.value = state.generatorUrl;
  if (showSuccessMessage) {
    els.statusValue.textContent = `Generator URL saved: ${state.generatorUrl}`;
    els.statusValue.className = 'stat-status status-ok';
  }
  return data;
}

async function ensureGeneratorUrlSaved(showSuccessMessage = false) {
  const currentValue = (els.expGeneratorUrl.value || '').trim();
  const savedValue = (state.generatorUrl || '').trim();
  if (!currentValue) {
    els.statusValue.textContent = 'Generator URL cannot be empty.';
    els.statusValue.className = 'stat-status status-fault';
    throw new Error('Generator URL cannot be empty');
  }
  if (currentValue === savedValue) {
    return { ok: true, generator_url: savedValue };
  }
  return await saveGeneratorUrl(showSuccessMessage);
}

function renderExpStatus(data) {
  if (!data) return;

  const active = data.active;
  state.expActive = active;

  // Status label with phase awareness
  const phaseState = data.phase_state || 'idle';
  let statusText = 'Idle';
  let statusClass = 'exp-idle';
  if (phaseState === 'waiting_for_trigger') {
    statusText = `Waiting for ${data.experiment_trigger || 'peak'}…`;
    statusClass = 'exp-waiting';
  } else if (phaseState === 'recording') {
    const cyc = data.current_cycle != null ? data.current_cycle.toFixed(1) : '?';
    statusText = `Recording ${cyc}/${data.experiment_cycles || '?'}`;
    statusClass = 'exp-active';
  } else if (phaseState === 'auto_stopped') {
    statusText = `Done (${data.row_count} rows, ${data.experiment_cycles} cycles)`;
    statusClass = 'exp-idle';
  } else if (data.row_count > 0) {
    statusText = `Done (${data.row_count} rows)`;
  }
  els.expStatus.textContent = statusText;
  els.expStatus.className = 'exp-stat-value ' + statusClass;

  const simRows = Number(data.row_count || 0);
  const genRows = Number(data.generator_row_count || 0);
  els.expRows.textContent = String(simRows);

  // Show recording elapsed if recording, otherwise total elapsed
  if (phaseState === 'recording' && data.recording_elapsed_s > 0) {
    const recEl = data.recording_elapsed_s || 0;
    const tgtEl = data.target_duration_s || 0;
    els.expElapsed.textContent = tgtEl > 0 ? `${recEl.toFixed(1)}/${tgtEl.toFixed(1)} s` : `${recEl.toFixed(1)} s`;
  } else {
    els.expElapsed.textContent = (active || data.elapsed_s > 0) ? `${(data.elapsed_s || 0).toFixed(1)} s` : '—';
  }

  // Progress bar
  if (active && data.target_duration_s > 0 && data.recording_elapsed_s >= 0) {
    const pct = Math.min(100, (data.recording_elapsed_s / data.target_duration_s) * 100);
    els.expProgress.style.display = '';
    els.expProgressFill.style.width = pct.toFixed(1) + '%';
    els.expProgressLabel.textContent = phaseState === 'waiting_for_trigger'
      ? `Waiting for ${data.experiment_trigger}…`
      : `Cycle ${(data.current_cycle || 0).toFixed(1)} / ${data.experiment_cycles}`;
  } else {
    els.expProgress.style.display = 'none';
  }

  if (data.generator_url) {
    state.generatorUrl = data.generator_url;
    if (document.activeElement !== els.expGeneratorUrl) {
      els.expGeneratorUrl.value = data.generator_url;
    }
  }

  // Generator sync status — show start AND stop results
  if (data.generator_stop_ok === false) {
    els.expGenSync.textContent = 'Stop FAILED';
    els.expGenSync.className = 'exp-stat-value exp-sync-fail';
    els.expGenSync.title = data.generator_sync_error || 'Generator did not acknowledge stop';
  } else if (data.generator_sync_ok === true) {
    els.expGenSync.textContent = 'Synced';
    els.expGenSync.className = 'exp-stat-value exp-sync-ok';
    els.expGenSync.title = '';
  } else if (data.generator_sync_ok === false) {
    els.expGenSync.textContent = 'Start failed';
    els.expGenSync.className = 'exp-stat-value exp-sync-fail';
    els.expGenSync.title = data.generator_sync_error || '';
  } else {
    els.expGenSync.textContent = '—';
    els.expGenSync.className = 'exp-stat-value exp-sync-wait';
    els.expGenSync.title = '';
  }

  els.expStartBtn.disabled = active || state.sweepActive;
  els.expStopBtn.disabled = !active;
  els.expRunId.disabled = active;
  els.expCycles.disabled = active;
  els.expTrigger.disabled = active;
  els.expGeneratorUrl.disabled = active;
  if (els.expSaveGeneratorUrlBtn) {
    els.expSaveGeneratorUrlBtn.disabled = active;
  }

  // Show download links if files exist and experiment is not active
  if (!active && (data.download_url || data.generator_download_url)) {
    const links = [];
    if (data.download_url && simRows > 0) {
      links.push(`<a href="${data.download_url}" download style="color:var(--accent);text-decoration:underline;font-weight:700">sim CSV</a>`);
    }
    if (data.generator_download_url && genRows > 0) {
      links.push(`<a href="${data.generator_download_url}" download style="color:var(--accent);text-decoration:underline;font-weight:700">generator CSV</a>`);
    }
    if (links.length) {
      els.expRows.innerHTML = `${simRows}/${genRows} — ${links.join(' · ')}`;
    }
  } else if (genRows > 0 && active) {
    els.expRows.textContent = `${simRows}/${genRows}`;
  }
}

async function pollExpStatus() {
  if (state.expInFlight) return;
  state.expInFlight = true;
  try {
    const data = await api('/api/experiment/status');
    renderExpStatus(data);
  } catch (_err) {
    // Silent — main status poll surfaces connection errors
  } finally {
    state.expInFlight = false;
  }
}

function scheduleExpPoll(delayMs = 1000) {
  clearTimeout(state.expPollTimer);
  state.expPollTimer = setTimeout(async () => {
    await pollExpStatus();
    // Poll faster while active
    scheduleExpPoll(state.expActive ? 1000 : 3000);
  }, delayMs);
}

async function fetchAndRenderLogList() {
  try {
    const logs = await api('/api/experiment/logs');
    state.expLogListCache = logs;
    renderLogList(logs);
  } catch (_err) {
    // Silent
  }
}

function renderLogList(logs) {
  if (!els.expLogList) return;
  if (!Array.isArray(logs) || logs.length === 0) {
    els.expLogList.innerHTML = '<span style="font-size:0.72rem;color:var(--muted)">No log files yet.</span>';
    return;
  }
  // Show most recent 8
  const shown = logs.slice(0, 8);
  els.expLogList.innerHTML = shown.map(log => {
    const href = `/api/experiment/download/${encodeURIComponent(log.name)}`;
    let label = log.name.replace('.csv', '');
    if (label.startsWith('wave_sim_')) label = `SIM · ${label.slice('wave_sim_'.length)}`;
    else if (label.startsWith('wave_genmon_')) label = `GEN · ${label.slice('wave_genmon_'.length)}`;
    return `<a class="exp-log-item" href="${href}" download title="${log.name}">` +
      `${label}` +
      `<span class="log-size">${formatFileSize(log.size_bytes)}</span></a>`;
  }).join('');
}

async function handleExpStart() {
  const runId = (els.expRunId.value || '').trim();
  const cycles = parseInt(els.expCycles.value, 10) || 6;
  const trigger = els.expTrigger.value || 'peak';
  try {
    els.expStartBtn.disabled = true;
    await ensureGeneratorUrlSaved(false);
    const data = await api('/api/experiment/start', 'POST', {
      run_id: runId,
      cycles,
      trigger,
    });
    renderExpStatus(data);
    if (data.ok) {
      els.statusValue.textContent = `Logging: waiting for ${trigger}… (${cycles} cycles, then auto-stop)`;
      els.statusValue.className = 'stat-status status-active';
    } else {
      els.statusValue.textContent = `Experiment start failed: ${data.error || 'unknown'}`;
      els.statusValue.className = 'stat-status status-fault';
      els.expStartBtn.disabled = false;
    }
  } catch (err) {
    els.statusValue.textContent = `Experiment start error: ${err.message}`;
    els.statusValue.className = 'stat-status status-fault';
    els.expStartBtn.disabled = false;
  }
}

async function handleExpStop() {
  try {
    els.expStopBtn.disabled = true;
    const data = await api('/api/experiment/stop', 'POST');
    renderExpStatus(data);

    // Build status message with generator sync result
    const parts = ['Logging stopped.'];
    if (data.generator_stop_ok === true) {
      parts.push('Generator notified OK.');
    } else if (data.generator_stop_ok === false) {
      parts.push('WARNING: Generator stop notification failed — stop it manually on the generator dashboard.');
    }
    if (data.download_url) {
      parts.push(data.generator_download_url ? 'CSV files ready for download.' : 'CSV ready for download.');
    }
    els.statusValue.textContent = parts.join(' ');
    els.statusValue.className = data.generator_stop_ok === false ? 'stat-status status-fault' : 'stat-status status-ok';

    // Refresh log list
    fetchAndRenderLogList();
  } catch (err) {
    els.statusValue.textContent = `Experiment stop error: ${err.message}`;
    els.statusValue.className = 'stat-status status-fault';
    els.expStopBtn.disabled = false;
  }
}

async function handleExpPing() {
  els.expPingBtn.disabled = true;
  els.expPingBtn.textContent = 'Pinging…';
  try {
    await ensureGeneratorUrlSaved(false);
    const data = await api('/api/generator/ping');
    if (data.ok) {
      els.expGenSync.textContent = 'Reachable';
      els.expGenSync.className = 'exp-stat-value exp-sync-ok';
      els.expGenSync.title = '';
      els.statusValue.textContent = `Generator reachable at ${data.generator_url}`;
      els.statusValue.className = 'stat-status status-ok';
    } else {
      els.expGenSync.textContent = 'Unreachable';
      els.expGenSync.className = 'exp-stat-value exp-sync-fail';
      els.expGenSync.title = data.error || '';
      els.statusValue.textContent = `Generator unreachable: ${data.error || 'unknown'}`;
      els.statusValue.className = 'stat-status status-fault';
    }
  } catch (err) {
    els.expGenSync.textContent = 'Error';
    els.expGenSync.className = 'exp-stat-value exp-sync-fail';
    els.statusValue.textContent = `Generator ping failed: ${err.message}`;
    els.statusValue.className = 'stat-status status-fault';
  } finally {
    els.expPingBtn.disabled = false;
    els.expPingBtn.textContent = 'Ping Generator';
  }
}

function bindExperimentButtons() {
  els.expStartBtn.addEventListener('click', handleExpStart);
  els.expStopBtn.addEventListener('click', handleExpStop);
  if (els.expSaveGeneratorUrlBtn) {
    els.expSaveGeneratorUrlBtn.addEventListener('click', async () => {
      try {
        els.expSaveGeneratorUrlBtn.disabled = true;
        await saveGeneratorUrl(true);
      } catch (err) {
        els.statusValue.textContent = `Generator URL save failed: ${err.message}`;
        els.statusValue.className = 'stat-status status-fault';
      } finally {
        if (!state.expActive) {
          els.expSaveGeneratorUrlBtn.disabled = false;
        }
      }
    });
  }
  els.expGeneratorUrl.addEventListener('keydown', async (event) => {
    if (event.key !== 'Enter') return;
    event.preventDefault();
    if (state.expActive) return;
    try {
      if (els.expSaveGeneratorUrlBtn) {
        els.expSaveGeneratorUrlBtn.disabled = true;
      }
      await saveGeneratorUrl(true);
    } catch (err) {
      els.statusValue.textContent = `Generator URL save failed: ${err.message}`;
      els.statusValue.className = 'stat-status status-fault';
    } finally {
      if (els.expSaveGeneratorUrlBtn && !state.expActive) {
        els.expSaveGeneratorUrlBtn.disabled = false;
      }
    }
  });
  els.expPingBtn.addEventListener('click', handleExpPing);
}


// ============================================================
// Frequency Sweep integration
// ============================================================

function renderSweepStatus(data) {
  if (!data) return;

  const active = data.active;
  state.sweepActive = active;

  // Status label
  const phase = data.step_status || 'idle';
  let statusText = 'Idle';
  let statusClass = 'exp-idle';
  if (phase === 'waiting_for_trigger') {
    statusText = 'Waiting for trigger…';
    statusClass = 'exp-waiting';
  } else if (phase === 'recording') {
    statusText = 'Recording';
    statusClass = 'exp-active';
  } else if (phase === 'done') {
    const total = data.total_steps || 0;
    statusText = `Done (${data.completed_steps}/${total} steps)`;
    statusClass = 'exp-idle';
  } else if (phase === 'aborted') {
    const total = data.total_steps || 0;
    statusText = `Aborted (${data.completed_steps}/${total})`;
    statusClass = 'exp-idle';
  }
  els.sweepStatus.textContent = statusText;
  els.sweepStatus.className = 'exp-stat-value ' + statusClass;

  // Step counter — show e.g. "2/3 @ T=3.50s"
  if (active && data.total_steps > 0) {
    const stepPeriod = (data.current_step_period != null)
      ? data.current_step_period.toFixed(2) + 's'
      : (data.steps && data.steps[data.current_step] != null
         ? data.steps[data.current_step].toFixed(2) + 's'
         : '?');
    els.sweepStep.textContent = `${data.current_step + 1}/${data.total_steps} @ T=${stepPeriod}`;
  } else if ((data.completed_steps || 0) > 0 && (data.total_steps || 0) > 0) {
    els.sweepStep.textContent = `${data.completed_steps}/${data.total_steps}`;
  } else {
    els.sweepStep.textContent = '—';
  }

  // Cycle counter — "2/4 @ T=3.50s"
  if (active && phase === 'recording') {
    const perStep = data.cycles_per_step || 0;
    const inStep = data.cycles_in_step || 0;
    els.sweepCycles.textContent = `${inStep}/${perStep}`;
  } else if (active) {
    els.sweepCycles.textContent = `0/${data.cycles_per_step || 0}`;
  } else {
    els.sweepCycles.textContent = '—';
  }

  // Progress bar — fraction of cycles completed across the whole sweep.
  // Each step contributes cycles_per_step cycles; current step contributes
  // cycles_in_step so far.
  const totalSteps = data.total_steps || 0;
  const perStep = data.cycles_per_step || 0;
  const totalCycles = totalSteps * perStep;
  if (active && totalCycles > 0) {
    const cyclesDone = (data.completed_steps || 0) * perStep + (data.cycles_in_step || 0);
    const pct = (cyclesDone / totalCycles) * 100;
    els.sweepProgress.style.display = '';
    els.sweepProgressFill.style.width = Math.min(100, pct).toFixed(1) + '%';
    const currPeriodLabel = (data.current_step_period != null)
      ? `T=${data.current_step_period.toFixed(2)}s` : '';
    els.sweepProgressLabel.textContent =
      `Step ${data.current_step + 1}/${totalSteps} ${currPeriodLabel} · ` +
      `cycle ${data.cycles_in_step || 0}/${perStep}`;
  } else if ((data.completed_steps || 0) > 0 && !active && totalSteps > 0) {
    els.sweepProgress.style.display = '';
    const pct = (data.completed_steps / totalSteps) * 100;
    els.sweepProgressFill.style.width = pct.toFixed(1) + '%';
    els.sweepProgressLabel.textContent = `${data.completed_steps}/${totalSteps} steps completed`;
  } else {
    els.sweepProgress.style.display = 'none';
  }

  // Button state
  els.sweepStartBtn.disabled = active || state.expActive;
  els.sweepStopBtn.disabled = !active;

  // Disable sweep inputs while running
  const inputsDisabled = active;
  els.sweepTargetPeriod.disabled = inputsDisabled;
  els.sweepCyclesPerStep.disabled = inputsDisabled;
  els.sweepStepSize.disabled = inputsDisabled;
  els.sweepTrigger.disabled = inputsDisabled;

  // Also disable experiment start during sweep
  if (active) {
    els.expStartBtn.disabled = true;
  }
}

async function handleSweepStart() {
  try {
    els.sweepStartBtn.disabled = true;
    await ensureGeneratorUrlSaved(false);
    const data = await api('/api/sweep/start', 'POST', {
      target_period: parseFloat(els.sweepTargetPeriod.value) || 2.0,
      cycles_per_step: parseInt(els.sweepCyclesPerStep.value, 10) || 4,
      step_size: parseFloat(els.sweepStepSize.value) || 0.5,
      trigger: els.sweepTrigger.value || 'peak',
    });
    renderSweepStatus(data);
    if (data.ok) {
      const stepList = (data.steps || []).map(p => p.toFixed(2)).join(' → ');
      els.statusValue.textContent =
        `Sweep armed: ${data.total_steps} step(s), ${stepList}s ` +
        `(A=${(data.amplitude || 0).toFixed(2)}m, ${data.cycles_per_step} cyc/step). ` +
        `Waiting for next ${data.trigger}…`;
      els.statusValue.className = 'stat-status status-active';
    } else {
      els.statusValue.textContent = `Sweep start failed: ${data.error || 'unknown'}`;
      els.statusValue.className = 'stat-status status-fault';
      els.sweepStartBtn.disabled = false;
    }
  } catch (err) {
    els.statusValue.textContent = `Sweep start error: ${err.message}`;
    els.statusValue.className = 'stat-status status-fault';
    els.sweepStartBtn.disabled = false;
  }
}

async function handleSweepStop() {
  try {
    els.sweepStopBtn.disabled = true;
    const data = await api('/api/sweep/stop', 'POST');
    renderSweepStatus(data);
    els.statusValue.textContent = `Sweep stopped. ${data.completed_steps || 0}/${data.total_steps || 0} steps completed.`;
    els.statusValue.className = 'stat-status status-ok';
    fetchAndRenderLogList();
  } catch (err) {
    els.statusValue.textContent = `Sweep stop error: ${err.message}`;
    els.statusValue.className = 'stat-status status-fault';
    els.sweepStopBtn.disabled = false;
  }
}

async function pollSweepStatus() {
  if (state.sweepInFlight) return;
  state.sweepInFlight = true;
  try {
    const data = await api('/api/sweep/status');
    renderSweepStatus(data);
    // Also update experiment status from the embedded experiment data
    if (data.experiment) {
      renderExpStatus(data.experiment);
    }
  } catch (_err) {
    // Silent
  } finally {
    state.sweepInFlight = false;
  }
}

function scheduleSweepPoll(delayMs = 1500) {
  clearTimeout(state.sweepPollTimer);
  state.sweepPollTimer = setTimeout(async () => {
    await pollSweepStatus();
    scheduleSweepPoll(state.sweepActive ? 800 : 3000);
  }, delayMs);
}

function bindSweepButtons() {
  els.sweepStartBtn.addEventListener('click', handleSweepStart);
  els.sweepStopBtn.addEventListener('click', handleSweepStop);
}

// ============================================================
// Init
// ============================================================

async function init() {
  updateCompactMode();
  setSensorDetailsVisible(state.showSensorDetails);
  window.addEventListener('resize', updateCompactMode);
  registerConfigInputs();
  bindButtons();
  bindKeyboard();
  bindExperimentButtons();
  bindSweepButtons();
  await refreshStatus();

  // Initial experiment status + log list
  await pollExpStatus();
  fetchAndRenderLogList();

  // Initial sweep status
  await pollSweepStatus();

  await sendHeartbeat();
  scheduleHeartbeatPoll(600);
  scheduleStatusPoll(800);
  scheduleExpPoll(1500);
  scheduleSweepPoll(2000);
}

init();
