/**
 * Lê Dương Auto — Google Apps Script Receiver & Pull-Queue (v2.2.0)
 * Dán vào: Google Sheets -> Tiện ích mở rộng -> Apps Script -> Deploy -> Manage deployments -> Edit -> New version
 * Execute as: Me | Who has access: Anyone (khuyên đặt SHARED_SECRET nếu chia sẻ URL)
 *
 * Hỗ trợ đầy đủ:
 *  - upload (mặc định, tương thích ngược v1.2.0): clear_keep_header / append_last_row / replace_all
 *  - config_save / config_get : đồng bộ cấu hình Job & profile (tự lọc sạch mọi password/secret/token!)
 *  - queue_add / queue_list / queue_snapshot / queue_claim / queue_progress / queue_cancel / queue_done : hàng đợi HTTPS
 *  - log_add / log_list : nhật ký chạy tập trung trên tab _LOG
 */

var DEFAULT_SHEET_ID = '1FScqlkvYp7VcebYv2PTZPk8olaoRAawW6cpxOOAm570';
var SHARED_SECRET = ''; // Tùy chọn: đặt chuỗi bí mật trùng ô Secret GGS trên Web / config.ini

var CONFIG_SHEET_NAME = '_CONFIG';
var QUEUE_SHEET_NAME = '_QUEUE';
var LOG_SHEET_NAME = '_LOG';

var CONFIG_HEADERS = ['key', 'updatedAt', 'updatedBy', 'jsonData'];
var QUEUE_HEADERS = ['id', 'createdAt', 'targetPc', 'jobKey', 'jobLabel', 'mode', 'status', 'startedAt', 'finishedAt', 'resultMsg', 'requestedBy', 'currentStep', 'stepLabel', 'updatedAt'];
var LOG_HEADERS = ['timestamp', 'pcName', 'jobKey', 'status', 'writtenRows', 'message'];

var SECRET_KEY_RE_ = /(^|_)(pass|password|passwd|pwd|secret|token|api_?key)($|_)/i;

function isSecretKey_(key) {
  var norm = String(key || '').replace(/([a-z0-9])([A-Z])/g, '$1_$2');
  return SECRET_KEY_RE_.test(norm);
}

function jsonOut_(obj) {
  return ContentService
    .createTextOutput(JSON.stringify(obj))
    .setMimeType(ContentService.MimeType.JSON);
}

function nowIso_() {
  return new Date().toISOString();
}

function stripSecrets_(val) {
  if (val === null || val === undefined) return val;
  if (Array.isArray(val)) {
    var arr = new Array(val.length);
    for (var i = 0; i < val.length; i++) {
      arr[i] = stripSecrets_(val[i]);
    }
    return arr;
  }
  if (typeof val === 'object') {
    var out = {};
    var keys = Object.keys(val);
    for (var j = 0; j < keys.length; j++) {
      var k = keys[j];
      if (isSecretKey_(k)) continue;
      out[k] = stripSecrets_(val[k]);
    }
    return out;
  }
  return val;
}

function getOrCreateSheet_(ss, name, headers) {
  var sheet = ss.getSheetByName(name);
  if (!sheet) {
    sheet = ss.insertSheet(name);
  }
  if (headers && headers.length > 0) {
    if (sheet.getLastRow() === 0 || sheet.getLastColumn() < headers.length) {
      sheet.getRange(1, 1, 1, headers.length).setValues([headers]);
    }
  }
  return sheet;
}

function normalizeRows_(rawRows) {
  if (!Array.isArray(rawRows) || !rawRows.length) return [];
  var maxCols = 0;
  for (var i = 0; i < rawRows.length; i++) {
    var r = Array.isArray(rawRows[i]) ? rawRows[i] : [rawRows[i]];
    if (r.length > maxCols) maxCols = r.length;
  }
  if (!maxCols) return [];
  var out = new Array(rawRows.length);
  for (var j = 0; j < rawRows.length; j++) {
    var src = Array.isArray(rawRows[j]) ? rawRows[j] : [rawRows[j]];
    var row = new Array(maxCols);
    for (var c = 0; c < maxCols; c++) {
      row[c] = src[c] === undefined || src[c] === null ? '' : src[c];
    }
    out[j] = row;
  }
  return out;
}

function lastNonEmptyRow_(sheet) {
  var lr = sheet.getLastRow();
  if (lr < 1) return 0;
  var lc = Math.max(1, sheet.getLastColumn());
  var chunk = 200;
  var end = lr;
  while (end >= 1) {
    var start = Math.max(1, end - chunk + 1);
    var vals = sheet.getRange(start, 1, end - start + 1, lc).getValues();
    for (var i = vals.length - 1; i >= 0; i--) {
      for (var c = 0; c < vals[i].length; c++) {
        if (vals[i][c] !== '' && vals[i][c] !== null) return start + i;
      }
    }
    end = start - 1;
  }
  return 0;
}

function rowToObj_(headers, row) {
  var obj = {};
  for (var i = 0; i < headers.length; i++) {
    var v = row[i];
    obj[headers[i]] = (v === undefined || v === null) ? '' : v;
  }
  return obj;
}

function appendLogRow_(ss, pcName, jobKey, status, writtenRows, message) {
  var logSheet = getOrCreateSheet_(ss, LOG_SHEET_NAME, LOG_HEADERS);
  var nextRow = Math.max(2, logSheet.getLastRow() + 1);
  logSheet.getRange(nextRow, 1, 1, LOG_HEADERS.length).setValues([[
    nowIso_(),
    String(pcName || '').slice(0, 80),
    String(jobKey || '').slice(0, 80),
    String(status || 'INFO').slice(0, 32),
    writtenRows === undefined || writtenRows === null || writtenRows === '' ? '' : writtenRows,
    String(message || '').slice(0, 500)
  ]]);
}

function handleConfigSave_(ss, payload) {
  var sheet = getOrCreateSheet_(ss, CONFIG_SHEET_NAME, CONFIG_HEADERS);
  var key = String(payload.key || 'default').trim().slice(0, 64) || 'default';
  var updatedBy = String(payload.updatedBy || 'web').trim().slice(0, 80);
  var cleanConfig = stripSecrets_(payload.config || {});
  var jsonStr = JSON.stringify(cleanConfig);
  if (jsonStr.length > 49000) {
    return jsonOut_({
      ok: false,
      error: 'Config quá lớn (' + jsonStr.length + ' ký tự, giới hạn 1 ô Sheet là 50.000). Hãy bớt các bước/Job cũ.'
    });
  }
  var updatedAt = nowIso_();
  var lr = sheet.getLastRow();
  var targetRow = 0;
  if (lr >= 2) {
    var keys = sheet.getRange(2, 1, lr - 1, 1).getValues();
    for (var i = 0; i < keys.length; i++) {
      if (String(keys[i][0] || '').trim() === key) {
        targetRow = i + 2;
        break;
      }
    }
  }
  if (!targetRow) targetRow = Math.max(2, lr + 1);
  sheet.getRange(targetRow, 1, 1, CONFIG_HEADERS.length).setValues([[key, updatedAt, updatedBy, jsonStr]]);
  return jsonOut_({
    ok: true,
    action: 'config_save',
    sheet: CONFIG_SHEET_NAME,
    key: key,
    updatedAt: updatedAt,
    size: jsonStr.length
  });
}

function handleConfigGet_(ss, payload) {
  var sheet = getOrCreateSheet_(ss, CONFIG_SHEET_NAME, CONFIG_HEADERS);
  var key = String(payload.key || 'default').trim().slice(0, 64) || 'default';
  var lr = sheet.getLastRow();
  if (lr >= 2) {
    var vals = sheet.getRange(2, 1, lr - 1, CONFIG_HEADERS.length).getValues();
    for (var i = vals.length - 1; i >= 0; i--) {
      if (String(vals[i][0] || '').trim() === key) {
        var parsed = null;
        try {
          parsed = stripSecrets_(JSON.parse(String(vals[i][3] || '{}')));
        } catch (err) {
          return jsonOut_({ ok: false, error: 'Lỗi đọc JSON trong _CONFIG: ' + err.message });
        }
        return jsonOut_({
          ok: true,
          action: 'config_get',
          sheet: CONFIG_SHEET_NAME,
          key: key,
          updatedAt: vals[i][1] || '',
          updatedBy: vals[i][2] || '',
          config: parsed
        });
      }
    }
  }
  return jsonOut_({
    ok: true,
    action: 'config_get',
    sheet: CONFIG_SHEET_NAME,
    key: key,
    updatedAt: '',
    updatedBy: '',
    config: null
  });
}

function handleQueueAdd_(ss, payload) {
  var sheet = getOrCreateSheet_(ss, QUEUE_SHEET_NAME, QUEUE_HEADERS);
  var id = 'Q_' + Date.now() + '_' + Math.floor(Math.random() * 10000);
  var createdAt = nowIso_();
  var targetPc = String(payload.targetPc || payload.pcName || '*').trim().slice(0, 80) || '*';
  var jobKey = String(payload.jobKey || '').trim().slice(0, 80);
  if (!jobKey) {
    return jsonOut_({ ok: false, error: 'Thiếu jobKey để đưa vào hàng đợi' });
  }
  var jobLabel = String(payload.jobLabel || jobKey).trim().slice(0, 120);
  var mode = String(payload.mode || 'sap').trim().toLowerCase() === 'zwms' ? 'zwms' : 'sap';
  var requestedBy = String(payload.requestedBy || 'web').trim().slice(0, 80);
  var nextRow = Math.max(2, sheet.getLastRow() + 1);
  sheet.getRange(nextRow, 1, 1, QUEUE_HEADERS.length).setValues([[
    id, createdAt, targetPc, jobKey, jobLabel, mode, 'PENDING', '', '', '', requestedBy, '', 'Đang chờ máy nhận lệnh...', createdAt
  ]]);
  return jsonOut_({
    ok: true,
    action: 'queue_add',
    sheet: QUEUE_SHEET_NAME,
    id: id,
    createdAt: createdAt,
    targetPc: targetPc,
    jobKey: jobKey,
    jobLabel: jobLabel,
    mode: mode,
    status: 'PENDING'
  });
}

function readQueueItems_(ss, limit, filterPc, filterStatus) {
  var sheet = getOrCreateSheet_(ss, QUEUE_SHEET_NAME, QUEUE_HEADERS);
  var lim = Math.max(1, Math.min(200, Number(limit) || 50));
  var fPc = String(filterPc || '').trim().toUpperCase();
  var fStatus = String(filterStatus || '').trim().toUpperCase();
  var lr = sheet.getLastRow();
  var items = [];
  if (lr >= 2) {
    var vals = sheet.getRange(2, 1, lr - 1, QUEUE_HEADERS.length).getValues();
    for (var i = vals.length - 1; i >= 0 && items.length < lim; i--) {
      var obj = rowToObj_(QUEUE_HEADERS, vals[i]);
      if (!obj.id) continue;
      if (fPc && fPc !== '*') {
        var rowPc = String(obj.targetPc || '').trim().toUpperCase();
        if (rowPc && rowPc !== '*' && rowPc !== fPc) continue;
      }
      if (fStatus && String(obj.status || '').trim().toUpperCase() !== fStatus) continue;
      items.push(obj);
    }
  }
  return items;
}

function handleQueueList_(ss, payload) {
  var items = readQueueItems_(ss, payload.limit, payload.targetPc, payload.status);
  return jsonOut_({
    ok: true,
    action: 'queue_list',
    sheet: QUEUE_SHEET_NAME,
    items: items
  });
}

function handleQueueClaim_(ss, payload) {
  var sheet = getOrCreateSheet_(ss, QUEUE_SHEET_NAME, QUEUE_HEADERS);
  var pcName = String(payload.targetPc || payload.pcName || '').trim().slice(0, 80);
  var pcUpper = pcName.toUpperCase();
  var lr = sheet.getLastRow();
  if (lr >= 2) {
    var vals = sheet.getRange(2, 1, lr - 1, QUEUE_HEADERS.length).getValues();
    for (var i = 0; i < vals.length; i++) {
      var rowStatus = String(vals[i][6] || '').trim().toUpperCase();
      if (rowStatus !== 'PENDING') continue;
      var rowPc = String(vals[i][2] || '').trim().toUpperCase();
      var matches = (!rowPc || rowPc === '*' || (pcUpper && rowPc === pcUpper));
      if (!matches) continue;
      var rowNum = i + 2;
      var startedAt = nowIso_();
      var claimNote = pcName ? ('Đang chạy trên ' + pcName) : 'Đang chạy';
      sheet.getRange(rowNum, 7, 1, 2).setValues([['RUNNING', startedAt]]);
      sheet.getRange(rowNum, 10).setValue(claimNote);
      sheet.getRange(rowNum, 12, 1, 3).setValues([['0/0', 'Đã nhận lệnh trên ' + (pcName || 'PC'), startedAt]]);
      vals[i][6] = 'RUNNING';
      vals[i][7] = startedAt;
      vals[i][9] = claimNote;
      vals[i][11] = '0/0';
      vals[i][12] = 'Đã nhận lệnh trên ' + (pcName || 'PC');
      vals[i][13] = startedAt;
      return jsonOut_({
        ok: true,
        action: 'queue_claim',
        sheet: QUEUE_SHEET_NAME,
        job: rowToObj_(QUEUE_HEADERS, vals[i])
      });
    }
  }
  return jsonOut_({
    ok: true,
    action: 'queue_claim',
    sheet: QUEUE_SHEET_NAME,
    job: null
  });
}

function handleQueueProgress_(ss, payload) {
  var sheet = getOrCreateSheet_(ss, QUEUE_SHEET_NAME, QUEUE_HEADERS);
  var id = String(payload.id || '').trim();
  if (!id) {
    return jsonOut_({ ok: false, error: 'Thiếu id lệnh queue_progress' });
  }
  var currentStep = String(payload.currentStep || '').trim().slice(0, 32);
  var stepLabel = String(payload.stepLabel || payload.message || '').trim().slice(0, 200);
  var updatedAt = nowIso_();
  var lr = sheet.getLastRow();
  if (lr >= 2) {
    var vals = sheet.getRange(2, 1, lr - 1, QUEUE_HEADERS.length).getValues();
    for (var i = vals.length - 1; i >= 0; i--) {
      if (String(vals[i][0] || '').trim() === id) {
        var rowNum = i + 2;
        var curStatus = String(vals[i][6] || '').trim().toUpperCase();
        sheet.getRange(rowNum, 12, 1, 3).setValues([[currentStep, stepLabel, updatedAt]]);
        return jsonOut_({
          ok: true,
          action: 'queue_progress',
          id: id,
          status: curStatus,
          currentStep: currentStep,
          stepLabel: stepLabel,
          updatedAt: updatedAt,
          cancelRequested: (curStatus === 'CANCEL')
        });
      }
    }
  }
  return jsonOut_({ ok: false, error: 'Không tìm thấy lệnh id=' + id });
}

function handleQueueCancel_(ss, payload) {
  var sheet = getOrCreateSheet_(ss, QUEUE_SHEET_NAME, QUEUE_HEADERS);
  var id = String(payload.id || '').trim();
  if (!id) {
    return jsonOut_({ ok: false, error: 'Thiếu id lệnh queue_cancel' });
  }
  var now = nowIso_();
  var reason = String(payload.message || 'Đã gửi lệnh hủy từ Web').slice(0, 300);
  var lr = sheet.getLastRow();
  if (lr >= 2) {
    var vals = sheet.getRange(2, 1, lr - 1, QUEUE_HEADERS.length).getValues();
    for (var i = vals.length - 1; i >= 0; i--) {
      if (String(vals[i][0] || '').trim() === id) {
        var rowNum = i + 2;
        var curStatus = String(vals[i][6] || '').trim().toUpperCase();
        if (curStatus === 'DONE' || curStatus === 'ERROR' || curStatus === 'CANCEL') {
          return jsonOut_({ ok: true, action: 'queue_cancel', id: id, status: curStatus, alreadyFinal: true });
        }
        sheet.getRange(rowNum, 7).setValue('CANCEL');
        sheet.getRange(rowNum, 9, 1, 2).setValues([[now, reason]]);
        sheet.getRange(rowNum, 13, 1, 2).setValues([[reason, now]]);
        appendLogRow_(ss, vals[i][2], vals[i][3], 'CANCEL', '', reason);
        return jsonOut_({ ok: true, action: 'queue_cancel', id: id, status: 'CANCEL', updatedAt: now });
      }
    }
  }
  return jsonOut_({ ok: false, error: 'Không tìm thấy lệnh id=' + id });
}

function handleQueueDone_(ss, payload) {
  var sheet = getOrCreateSheet_(ss, QUEUE_SHEET_NAME, QUEUE_HEADERS);
  var id = String(payload.id || '').trim();
  if (!id) {
    return jsonOut_({ ok: false, error: 'Thiếu id lệnh queue_done' });
  }
  var rawStatus = String(payload.status || 'DONE').trim().toUpperCase();
  var nextStatus = rawStatus === 'ERROR' ? 'ERROR' : (rawStatus === 'CANCEL' ? 'CANCEL' : 'DONE');
  var finishedAt = nowIso_();
  var resultMsg = String(payload.resultMsg || payload.message || '').slice(0, 500);
  var pcName = String(payload.pcName || payload.targetPc || '').trim().slice(0, 80);
  var writtenRows = payload.writtenRows !== undefined ? payload.writtenRows : '';
  var lr = sheet.getLastRow();
  if (lr >= 2) {
    var vals = sheet.getRange(2, 1, lr - 1, QUEUE_HEADERS.length).getValues();
    for (var i = vals.length - 1; i >= 0; i--) {
      if (String(vals[i][0] || '').trim() === id) {
        var rowNum = i + 2;
        sheet.getRange(rowNum, 7).setValue(nextStatus);
        sheet.getRange(rowNum, 9, 1, 2).setValues([[finishedAt, resultMsg]]);
        sheet.getRange(rowNum, 13, 1, 2).setValues([[resultMsg || nextStatus, finishedAt]]);
        appendLogRow_(ss, pcName || vals[i][2], vals[i][3], nextStatus, writtenRows, resultMsg);
        return jsonOut_({
          ok: true,
          action: 'queue_done',
          id: id,
          status: nextStatus,
          finishedAt: finishedAt
        });
      }
    }
  }
  return jsonOut_({ ok: false, error: 'Không tìm thấy lệnh id=' + id });
}

function handleLogAdd_(ss, payload) {
  appendLogRow_(ss, payload.pcName, payload.jobKey, payload.status || 'INFO', payload.writtenRows, payload.message);
  return jsonOut_({ ok: true, action: 'log_add', sheet: LOG_SHEET_NAME });
}

function readLogItems_(ss, limit) {
  var sheet = getOrCreateSheet_(ss, LOG_SHEET_NAME, LOG_HEADERS);
  var lim = Math.max(1, Math.min(200, Number(limit) || 50));
  var lr = sheet.getLastRow();
  var items = [];
  if (lr >= 2) {
    var vals = sheet.getRange(2, 1, lr - 1, LOG_HEADERS.length).getValues();
    for (var i = vals.length - 1; i >= 0 && items.length < lim; i--) {
      items.push(rowToObj_(LOG_HEADERS, vals[i]));
    }
  }
  return items;
}

function handleLogList_(ss, payload) {
  var items = readLogItems_(ss, payload.limit);
  return jsonOut_({
    ok: true,
    action: 'log_list',
    sheet: LOG_SHEET_NAME,
    items: items
  });
}

function handleQueueSnapshot_(ss, payload) {
  var limit = Math.max(1, Math.min(200, Number(payload.limit) || 30));
  return jsonOut_({
    ok: true,
    action: 'queue_snapshot',
    version: '2.2.0',
    sheetId: ss.getId(),
    queue: readQueueItems_(ss, limit, payload.targetPc, payload.status),
    logs: readLogItems_(ss, limit)
  });
}

function openTargetSpreadsheet_(sheetId) {
  var cleanId = String(sheetId || '').trim();
  if (cleanId) {
    try {
      return SpreadsheetApp.openById(cleanId);
    } catch (openErr) {
      var activeFallback = null;
      try { activeFallback = SpreadsheetApp.getActiveSpreadsheet(); } catch (_) {}
      if (activeFallback) return activeFallback;
      throw openErr;
    }
  }
  var active = null;
  try { active = SpreadsheetApp.getActiveSpreadsheet(); } catch (_) {}
  if (active) return active;
  if (DEFAULT_SHEET_ID) {
    return SpreadsheetApp.openById(DEFAULT_SHEET_ID);
  }
  throw new Error('Không mở được Google Sheet: hãy gắn Code.gs vào trong Sheet (Tiện ích mở rộng → Apps Script) hoặc kiểm tra quyền Sheet ID.');
}

function doGet() {
  return jsonOut_({
    ok: true,
    service: 'duongkaka-auto-ggs',
    version: '2.2.0',
    hasDefaultSheetId: Boolean(DEFAULT_SHEET_ID),
    requiresSecret: Boolean(SHARED_SECRET),
    supports: [
      'upload',
      'config_save',
      'config_get',
      'queue_add',
      'queue_list',
      'queue_snapshot',
      'queue_claim',
      'queue_progress',
      'queue_cancel',
      'queue_done',
      'log_add',
      'log_list'
    ]
  });
}

function doPost(e) {
  var lock = LockService.getScriptLock();
  try {
    if (!e || !e.postData || !e.postData.contents) {
      return jsonOut_({ ok: false, error: 'Empty POST body' });
    }
    var payload = JSON.parse(e.postData.contents);
    if (SHARED_SECRET && payload.secret !== SHARED_SECRET) {
      return jsonOut_({ ok: false, error: 'Invalid secret' });
    }

    lock.waitLock(20000);
    var sheetId = String(payload.sheetId || DEFAULT_SHEET_ID).trim();
    var ss = openTargetSpreadsheet_(sheetId);
    var action = String(payload.action || 'upload').trim().toLowerCase();

    if (action === 'config_save') return handleConfigSave_(ss, payload);
    if (action === 'config_get') return handleConfigGet_(ss, payload);
    if (action === 'queue_add') return handleQueueAdd_(ss, payload);
    if (action === 'queue_list') return handleQueueList_(ss, payload);
    if (action === 'queue_snapshot') return handleQueueSnapshot_(ss, payload);
    if (action === 'queue_claim') return handleQueueClaim_(ss, payload);
    if (action === 'queue_progress') return handleQueueProgress_(ss, payload);
    if (action === 'queue_cancel') return handleQueueCancel_(ss, payload);
    if (action === 'queue_done') return handleQueueDone_(ss, payload);
    if (action === 'log_add') return handleLogAdd_(ss, payload);
    if (action === 'log_list') return handleLogList_(ss, payload);
    if (action !== 'upload' && action !== '') {
      return jsonOut_({ ok: false, error: 'Action không được hỗ trợ: ' + action + '. Hãy cập nhật Code.gs v2.2.0!' });
    }

    // Mặc định: upload dữ liệu Excel/CSV vào sheet đích (tương thích ngược v1.2.0)
    var sheetName = String(payload.sheetName || '').trim();
    var sheet = sheetName ? ss.getSheetByName(sheetName) : ss.getSheets()[0];
    if (!sheet && sheetName) {
      sheet = ss.insertSheet(sheetName);
    }

    var mode = payload.mode === 'append_last_row'
      ? 'append_last_row'
      : (payload.mode === 'replace_all' ? 'replace_all' : 'clear_keep_header');
    var rows = normalizeRows_(payload.rows || []);

    if (mode === 'replace_all') {
      sheet.clearContents();
      if (rows.length > 0) {
        sheet.getRange(1, 1, rows.length, rows[0].length).setValues(rows);
      }
      return jsonOut_({
        ok: true,
        mode: mode,
        sheet: sheet.getName(),
        startRow: 1,
        written: rows.length
      });
    }

    if (mode === 'clear_keep_header') {
      var lastRow = sheet.getLastRow();
      var maxCols = Math.max(sheet.getMaxColumns(), rows.length ? rows[0].length : 1);
      if (lastRow > 1) {
        sheet.getRange(2, 1, lastRow - 1, maxCols).clearContent();
      }
      if (rows.length > 0) {
        sheet.getRange(2, 1, rows.length, rows[0].length).setValues(rows);
      }
      return jsonOut_({
        ok: true,
        mode: mode,
        sheet: sheet.getName(),
        startRow: 2,
        written: rows.length
      });
    }

    var startRow = Math.max(2, lastNonEmptyRow_(sheet) + 1);
    if (rows.length > 0) {
      sheet.getRange(startRow, 1, rows.length, rows[0].length).setValues(rows);
    }
    return jsonOut_({
      ok: true,
      mode: mode,
      sheet: sheet.getName(),
      startRow: startRow,
      written: rows.length
    });
  } catch (err) {
    return jsonOut_({ ok: false, error: err && err.message ? err.message : String(err) });
  } finally {
    try { lock.releaseLock(); } catch (_) {}
  }
}
