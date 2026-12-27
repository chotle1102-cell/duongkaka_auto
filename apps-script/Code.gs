/**
 * duongkaka auto — Google Apps Script Receiver
 * Dán vào: Google Sheets -> Tiện ích mở rộng -> Apps Script -> Deploy -> New deployment -> Web app
 * Execute as: Me | Who has access: Anyone (hoặc bảo vệ bằng payload.secret)
 */

var DEFAULT_SHEET_ID = '1FScqlkvYp7VcebYv2PTZPk8olaoRAawW6cpxOOAm570';
var SHARED_SECRET = ''; // Tùy chọn: đặt chuỗi bí mật trùng với cấu hình trên Web nếu muốn khóa API

function jsonOut_(obj) {
  return ContentService
    .createTextOutput(JSON.stringify(obj))
    .setMimeType(ContentService.MimeType.JSON);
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

function doGet() {
  return jsonOut_({
    ok: true,
    service: 'duongkaka-auto-ggs',
    version: '1.2.0',
    hasDefaultSheetId: Boolean(DEFAULT_SHEET_ID),
    requiresSecret: Boolean(SHARED_SECRET)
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
    var ss = sheetId ? SpreadsheetApp.openById(sheetId) : SpreadsheetApp.getActiveSpreadsheet();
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
