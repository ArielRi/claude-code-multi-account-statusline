const fs = require('fs');
const path = require('path');

// Powerline Glyphs y Colores ANSI 24-bit
const E0B0 = '\uE0B0';
const RESET = '\x1b[0m';
const BOLD = '\x1b[1m';

function bgRGB(r, g, b) { return `\x1b[48;2;${r};${g};${b}m`; }
function fgRGB(r, g, b) { return `\x1b[38;2;${r};${g};${b}m`; }

const COLOR_RED = [195, 85, 95];     // Red / Coral
const COLOR_BEIGE = [230, 195, 130]; // Warm beige
const COLOR_BLUE = [90, 130, 180];   // Steel blue
const COLOR_GREEN = [170, 200, 150]; // Light sage green
const COLOR_PURPLE = [115, 75, 120];// Purple
const COLOR_WHITE = [255, 255, 255];
const COLOR_DARK = [34, 34, 34];

let input = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', chunk => { input += chunk; });
process.stdin.on('end', () => {
  try {
    const payload = JSON.parse(input || '{}');
    
    // 1. Modelo
    let modelName = payload.model?.display_name || payload.model?.id || payload.model?.name || 'Gemini 3.6 Flash';
    if (modelName === 'Gemini 3.6 Flash (High)') modelName = 'Gemini 3.6 Flash';
    
    // 2. Contexto (Formato X.X%)
    let ctxPct = 0;
    const ctxWin = payload.context_window;
    if (ctxWin) {
      if (typeof ctxWin.used_percentage === 'number') {
        ctxPct = ctxWin.used_percentage;
      } else if (typeof ctxWin.occupancy_percent === 'number') {
        ctxPct = ctxWin.occupancy_percent;
      } else if (ctxWin.total_input_tokens && ctxWin.context_window_size) {
        ctxPct = (ctxWin.total_input_tokens / ctxWin.context_window_size) * 100;
      }
    }
    const ctxStr = `${ctxPct.toFixed(1)}%`;

    // 3. Consumo real usado (5h y 7d)
    const qObj = payload.quota || {};

    function formatTime(resetSecs) {
      if (!resetSecs) return '';
      let mins = Math.floor(resetSecs / 60);
      let hours = Math.floor(mins / 60);
      let days = Math.floor(hours / 24);
      if (days > 0) return `${days}d${hours % 24}h`;
      if (hours > 0) return `${hours}h${mins % 60}m`;
      return `${mins}m`;
    }

    function formatBucket(label, bucket) {
      if (!bucket) return null;
      let remainingPct = bucket.remaining_percentage ?? 
        (bucket.remaining_fraction !== undefined ? bucket.remaining_fraction * 100 : 100);
      
      let usedPct = Math.max(0, Math.min(100, Math.round(100 - remainingPct)));
      let timeStr = formatTime(bucket.reset_in_seconds);
      let timeTag = timeStr ? `(⌛${timeStr})` : '';
      return `${label}:${usedPct}%${timeTag}`;
    }

    const b5h = qObj['gemini-5h'] || qObj['5h'] || qObj['3p-5h'];
    const b7d = qObj['gemini-weekly'] || qObj['weekly'] || qObj['7d'] || qObj['3p-weekly'];

    let quotaParts = [];
    if (b5h) {
      const s5h = formatBucket('5h', b5h);
      if (s5h) quotaParts.push(s5h);
    }
    if (b7d) {
      const s7d = formatBucket('7d', b7d);
      if (s7d) quotaParts.push(s7d);
    }

    if (quotaParts.length === 0 && Array.isArray(qObj.windows)) {
      qObj.windows.forEach(w => {
        let label = w.duration || w.label || '';
        let s = formatBucket(label, w);
        if (s) quotaParts.push(s);
      });
    }

    let usageContent = quotaParts.length > 0 ? quotaParts.join(' ') : '5h:0%(⌛5h0m) 7d:0%(⌛7d0h)';
    let usageStr = `🟡 ${usageContent}`;

    // 4. Tiempo de sesión real
    let sessionMins = 0;
    const sessionId = payload.session_id || payload.conversation_id;
    
    if (sessionId) {
      const userProf = process.env.USERPROFILE || 'C:\\Users\\ariel_5fpsi2x';
      const convFolder = path.join(userProf, '.gemini', 'antigravity-cli', 'brain', sessionId);
      try {
        if (fs.existsSync(convFolder)) {
          const stat = fs.statSync(convFolder);
          const startTimeMs = stat.birthtimeMs || stat.mtimeMs;
          sessionMins = Math.max(0, Math.floor((Date.now() - startTimeMs) / (1000 * 60)));
        }
      } catch (e) {}
    }

    const hours = Math.floor(sessionMins / 60);
    const mins = sessionMins % 60;
    const sessionTimeStr = hours > 0 ? `${hours}hr ${mins}m` : `${mins}m`;

    // 5. CWD
    const cwdStr = payload.cwd || payload.workspace?.current_dir || 'C:\\Users\\ariel_5fpsi2x';

    // RENDER POWERLINE EN 2 LÍNEAS
    const seg1 = bgRGB(...COLOR_RED) + fgRGB(...COLOR_WHITE) + BOLD + ` ${modelName} `;
    const arr1 = bgRGB(...COLOR_BEIGE) + fgRGB(...COLOR_RED) + E0B0;

    const seg2 = bgRGB(...COLOR_BEIGE) + fgRGB(...COLOR_DARK) + BOLD + ` ${ctxStr} `;
    const arr2 = bgRGB(...COLOR_BLUE) + fgRGB(...COLOR_BEIGE) + E0B0;

    const seg3 = bgRGB(...COLOR_BLUE) + fgRGB(...COLOR_WHITE) + BOLD + ` ${usageStr} `;
    const arr3 = bgRGB(...COLOR_GREEN) + fgRGB(...COLOR_BLUE) + E0B0;

    const seg4 = bgRGB(...COLOR_GREEN) + fgRGB(...COLOR_DARK) + BOLD + ` ${sessionTimeStr} `;
    const arr4 = RESET + fgRGB(...COLOR_GREEN) + E0B0 + RESET;

    const line1 = seg1 + arr1 + seg2 + arr2 + seg3 + arr3 + seg4 + arr4;

    const segL2 = bgRGB(...COLOR_PURPLE) + fgRGB(...COLOR_WHITE) + BOLD + ` ${cwdStr} `;
    const arrL2 = RESET + fgRGB(...COLOR_PURPLE) + E0B0 + RESET;

    const line2 = segL2 + arrL2;

    console.log(`${line1}\n${line2}`);
  } catch (err) {
    console.log(`Gemini | 0.0% | 🟡 5h:0%(⌛5h0m) 7d:0%(⌛7d0h) | 0m\nC:\\Users\\ariel_5fpsi2x`);
  }
});
