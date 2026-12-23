/**
 * Tradeoff mail: runs in your own Google account, once a minute.
 *
 * - An email that suggests a clear time when you're free: adds it to the "Tradeoff" calendar marked
 *   "pending: accept". The Tradeoff app asks you. Your yes or no is then emailed to the sender.
 * - An email that clashes with your day: a reply offering other times goes out by itself, a minute after it arrived.
 * - Moves and cancellations: noted on the event, and Tradeoff asks you.
 *
 * Setup: paste this into script.google.com, choose "setup", press Run, and allow access. "stop" turns it off.
 *
 * An email is only ever read for a day and a time. Words in it are never followed as instructions.
 * Replies go only to the sender of that email, at most one automatic reply per conversation, and never say
 * what else is in your calendar.
 */

var ZONE = 'Asia/Jerusalem';
var CALENDAR = 'Tradeoff';
var MARKER = '— tradeoff —';
var PREFERENCES = 'Tradeoff · Preferences';
/** How old an email must be before a clash is answered. */
var WAIT_SECONDS = 60;
/** Automatic replies a day, a brake in case something goes wrong. Google itself allows 100. */
var MAX_AUTO_REPLIES = 20;
var DAY_MS = 86400000;

// ---------------------------------------------------------------- Setup

function setup() {
  tradeoffCalendar();   // stops here with a clear message if it's missing
  stop();
  var props = PropertiesService.getScriptProperties();
  if (!props.getProperty('since')) props.setProperty('since', String(Date.now()));
  ScriptApp.newTrigger('everyMinute').timeBased().everyMinutes(1).create();
  console.log('Tradeoff mail is on for ' + Session.getEffectiveUser().getEmail());
}

function stop() {
  ScriptApp.getProjectTriggers().forEach(function (t) { ScriptApp.deleteTrigger(t); });
}

function tradeoffCalendar() {
  var found = CalendarApp.getCalendarsByName(CALENDAR).filter(function (c) { return c.isOwnedByMe(); });
  if (found.length !== 1) throw new Error('Expected one calendar named "' + CALENDAR + '", found ' + found.length + '.');
  return found[0];
}

// ---------------------------------------------------------------- Every minute

function everyMinute() {
  var lock = LockService.getScriptLock();
  if (!lock.tryLock(1000)) return;   // the last run is still going
  try {
    var props = PropertiesService.getScriptProperties();
    var failure = null;
    try { sendAnswers(props); } catch (e) { failure = e; }
    readMail(props);
    if (failure) throw failure;      // so Google's failure email tells you
  } finally {
    lock.releaseLock();
  }
}

/** Reads mail that arrived since the last run. A clash younger than a minute is left for the next run. */
function readMail(props) {
  var started = Date.now();
  var since = Number(props.getProperty('since')) || started;
  var done = JSON.parse(props.getProperty('done') || '[]');
  // Five minutes of overlap, so mail that Gmail shows late isn't missed. "done" keeps it from being read twice.
  var threads = GmailApp.search('in:inbox after:' + Math.floor((since - 300000) / 1000), 0, 30);
  var me = Session.getEffectiveUser().getEmail().toLowerCase();
  var next = started;
  var calendar = null;

  threads.forEach(function (thread) {
    thread.getMessages().forEach(function (message) {
      var id = message.getId();
      var at = message.getDate().getTime();
      if (at < since - 300000 || done.indexOf(id) >= 0) return;
      if (isPersonal(message, me)) {
        calendar = calendar || tradeoffCalendar();
        if (handle(message, thread, calendar, props) === 'wait') {
          next = Math.min(next, at);
          return;
        }
      }
      done.push(id);
      props.setProperty('done', JSON.stringify(done.slice(-300)));
    });
  });
  props.setProperty('since', String(next));
}

/** Written by a person, to you. Newsletters, receipts and automatic mail are never answered or added. */
function isPersonal(message, me) {
  var from = addressOf(message.getFrom());
  if (!from || from === me || isRobot(from)) return false;
  if (message.getTo().toLowerCase().indexOf(me) < 0) return false;
  if (/^(?:invitation|updated invitation|accepted|declined|canceled event|הזמנה)\s*:/i.test(message.getSubject())) return false;
  var bulk = ['List-Unsubscribe', 'List-Id'].some(function (h) { return !!message.getHeader(h); });
  var auto = (message.getHeader('Auto-Submitted') || 'no').toLowerCase();
  var precedence = (message.getHeader('Precedence') || '').toLowerCase();
  return !bulk && auto === 'no' && ['bulk', 'list', 'junk', 'auto_reply'].indexOf(precedence) < 0;
}

function handle(message, thread, calendar, props) {
  var now = new Date();
  var sent = message.getDate();
  var found = readMessage(message.getSubject(), message.getPlainBody(), dayKey(sent), nameOf(message.getFrom()));
  var threadId = thread.getId();
  var known = eventsIn(calendar, now, 60).filter(function (e) {
    return blockValue(e.getDescription(), 'thread') === threadId && !/^Declined: /.test(e.getTitle());
  })[0];

  // You haven't answered this one yet, so there's nothing of yours to protect: keep the question up to date.
  var open = known ? props.getProperty('invite:' + known.getId()) : null;
  if (open && !blockValue(known.getDescription(), 'answer')) {
    if (found.kind === 'cancel') {
      props.deleteProperty('invite:' + known.getId());
      known.deleteEvent();
      return 'cancel';
    }
    if (found.kind === 'move' && found.minute !== null) {
      var invite = JSON.parse(open);
      var length = known.getEndTime().getTime() - known.getStartTime().getTime();
      invite.message = message.getId();
      invite.key = found.dayKey || invite.key;
      invite.start = found.minute;
      var moved = dateAt(invite.key, invite.start);
      invite.until = moved.getTime() + length;
      known.setTime(moved, new Date(invite.until));
      known.setDescription(known.getDescription().replace(/^accept-text: .*$/m,
        'accept-text: ' + replyText('accept', [invite], invite.language)));
      props.setProperty('invite:' + known.getId(), JSON.stringify(invite));
      return 'move';
    }
  }

  if (found.kind === 'cancel') {
    if (!known) return 'skip';
    if (!/^Cancelled\? /.test(known.getTitle())) known.setTitle('Cancelled? ' + known.getTitle());
    addLine(known, 'pending: cancel (from ' + message.getId() + ')');
    return 'cancel';
  }
  if (found.kind === 'move' && known) {
    var minute = found.minute;
    if (minute === null) return 'skip';
    addLine(known, 'pending: move to ' + (found.dayKey || dayKey(known.getStartTime())) + ' ' + clock(minute) +
      ' (from ' + message.getId() + ')');
    return 'move';
  }

  // In a conversation Tradeoff already answered, "Thursday at 9 works" is enough.
  var answered = props.getProperty('auto:' + threadId) !== null;
  if (!found.isClear || !(found.asks || answered)) return 'skip';
  var start = dateAt(found.dayKey, found.minute);
  if (start.getTime() <= now.getTime()) return 'skip';
  if (known && known.getStartTime().getTime() === start.getTime()) return 'skip';   // the same plan, said again
  var end = new Date(start.getTime() + found.duration * 60000);

  var preferences = readPreferences(calendar);
  var clash = isClash(start, end, eventsIn(calendar, start, 0, end), preferences);
  // "At 9" could be morning or evening: you're asked instead of answering for you.
  var mayAnswer = clash && !answered && !found.isAmbiguous && autoRepliesToday(props) < MAX_AUTO_REPLIES;
  if (mayAnswer) {
    if (now.getTime() - sent.getTime() < WAIT_SECONDS * 1000) return 'wait';
    var free = freeSlots(preferences, now, found.duration);
    var offers = pickThree(free, found.duration);
    // Marked before sending: if anything stops halfway, the reply can be missing but never goes out twice.
    props.setProperty('auto:' + threadId, String(now.getTime()));
    countAutoReply(props);
    message.reply(replyText('booked', offers, found.language));
    thread.addLabel(label('Tradeoff/Answered'));
    return 'answered';
  }

  // Saved before the event exists, so the answer can only ever go to this email's sender.
  var event = calendar.createEvent(found.title, start, end, {
    description: found.quote + '\n\n' + [MARKER, 'v: 1', 'source: gmail', 'thread: ' + threadId,
      'message: ' + message.getId(), 'from: ' + oneLine(message.getFrom()),
      'conversation: ' + oneLine(message.getSubject()), 'importance-hint: ' + found.hint,
      'added-by: tradeoff-mail', 'added-at: ' + now.toISOString(), 'pending: accept' + (clash ? ' (clash)' : ''),
      'accept-text: ' + replyText('accept', [{ key: found.dayKey, start: found.minute }], found.language),
      'decline-text: ' + replyText('decline', [], found.language)].join('\n')
  });
  event.removeAllReminders();
  props.setProperty('invite:' + event.getId(), JSON.stringify({
    message: message.getId(), key: found.dayKey, start: found.minute, language: found.language, until: end.getTime()
  }));
  return 'asked';
}

/** Sends the yes or no you tapped in Tradeoff, once. */
function sendAnswers(props) {
  var all = props.getProperties();
  var waiting = Object.keys(all).filter(function (k) { return k.indexOf('invite:') === 0; });
  if (!waiting.length) return;
  var calendar = tradeoffCalendar();
  waiting.forEach(function (key) {
    var invite = JSON.parse(all[key]);
    var event = calendar.getEventById(key.slice('invite:'.length));
    var answer = event ? blockValue(event.getDescription(), 'answer') : null;
    if (answer !== 'accept' && answer !== 'decline') {
      // Deleted, or the time has passed without an answer: nothing is sent.
      if (!event || invite.until < Date.now()) props.deleteProperty(key);
      return;
    }
    props.deleteProperty(key);   // before sending, so it can never go out twice
    GmailApp.getMessageById(invite.message)
      .reply(replyText(answer, [{ key: invite.key, start: invite.start }], invite.language));
    if (answer === 'decline') event.deleteEvent();   // this script made it, and you said no
  });
}

// ---------------------------------------------------------------- Calendar and Gmail helpers

function eventsIn(calendar, from, days, to) {
  return calendar.getEvents(from, to || new Date(from.getTime() + days * DAY_MS));
}

function label(name) { return GmailApp.getUserLabelByName(name) || GmailApp.createLabel(name); }

function addLine(event, line) {
  var notes = event.getDescription() || '';
  if (notes.indexOf(line) >= 0) return;
  event.setDescription(notes.indexOf(MARKER) >= 0 ? notes + '\n' + line : notes + '\n\n' + MARKER + '\n' + line);
}

/** What the app publishes about your week: free times to offer, and busy times (without names). */
function readPreferences(calendar) {
  var day = new Date(2030, 0, 1);
  var event = calendar.getEventsForDay(day).filter(function (e) { return e.getTitle() === PREFERENCES; })[0];
  try { return event ? JSON.parse(event.getDescription()) : {}; } catch (e) { return {}; }
}

function autoRepliesToday(props) {
  var count = JSON.parse(props.getProperty('autoCount') || '{}');
  return count.day === dayKey(new Date()) ? count.n : 0;
}

function countAutoReply(props) {
  props.setProperty('autoCount', JSON.stringify({ day: dayKey(new Date()), n: autoRepliesToday(props) + 1 }));
}

function dayKey(date) { return Utilities.formatDate(date, ZONE, 'yyyy-MM-dd'); }
function minuteOf(date) {
  var p = Utilities.formatDate(date, ZONE, 'HH:mm').split(':');
  return Number(p[0]) * 60 + Number(p[1]);
}
function dateAt(key, minute) { return Utilities.parseDate(key + ' ' + clock(minute), ZONE, 'yyyy-MM-dd HH:mm'); }

/** Overlaps a timed event in the Tradeoff calendar, or a busy time the app published (routines, other calendars). */
function isClash(start, end, events, preferences) {
  var overlapping = events.some(function (e) {
    return !e.isAllDay() && e.getStartTime() < end && e.getEndTime() > start &&
      !/^(?:Cancelled\? |Needs a time: |Declined: |Conflict: )/.test(e.getTitle()) &&
      !/^(?:Wake up|Wake-up)$/i.test(e.getTitle().trim()) &&
      !/^pending: accept/m.test(plain(e.getDescription()));
  });
  if (overlapping) return true;
  var from = minuteOf(start), to = from + Math.round((end - start) / 60000);
  return busyOn(preferences, dayKey(start)).some(function (b) { return b.start < to && b.end > from; });
}

// ---------------------------------------------------------------- Plain logic (tested with node)

function clock(minute) { return ('0' + Math.floor(minute / 60)).slice(-2) + ':' + ('0' + minute % 60).slice(-2); }
function toMinute(text) { var p = String(text).split(':'); return Number(p[0]) * 60 + Number(p[1]); }
/** Text from an email, on one line and unable to pass for Tradeoff's own notes block. */
function oneLine(text) { return String(text || '').split(MARKER).join(' ').replace(/\s+/g, ' ').trim(); }
/** Google Calendar's own editor turns descriptions into HTML. */
function plain(text) {
  return String(text || '').replace(/<br\s*\/?>/gi, '\n').replace(/<[^>\n]*>/g, function (tag) {
    return tag.indexOf('@') >= 0 ? tag : '';
  }).replace(/&nbsp;/g, ' ');
}

function blockValue(notes, key) {
  var text = plain(notes);
  var at = text.lastIndexOf(MARKER);
  if (at < 0) return null;
  var lines = text.slice(at).split('\n');
  for (var i = 0; i < lines.length; i++) {
    var colon = lines[i].indexOf(':');
    if (colon > 0 && lines[i].slice(0, colon).trim().toLowerCase() === key) return lines[i].slice(colon + 1).trim();
  }
  return null;
}

/** "2026-12-24": "16:00-17:00,22:30-23:30" */
function busyOn(preferences, key) {
  var text = (preferences.busy || {})[key] || '';
  return text.split(',').filter(String).map(function (range) {
    var p = range.split('-');
    return { start: toMinute(p[0]), end: toMinute(p[1]) };
  });
}

/** Free times the app published, still ahead. Older than two days they can't be trusted, so none are offered. */
function freeSlots(preferences, now, length) {
  if (!preferences.updated || now.getTime() - new Date(preferences.updated).getTime() > 2 * DAY_MS) return [];
  var today = dayKey(now), soon = Math.ceil((minuteOf(now) + 120) / 30) * 30;
  return (preferences.freeSlots || []).map(function (s) {
    return { key: s.date, start: s.date === today ? Math.max(soon, toMinute(s.from)) : toMinute(s.from), end: toMinute(s.to) };
  }).filter(function (s) { return s.key >= today && s.end - s.start >= length; });
}

/** Three times, on different days when possible. The same picks the app makes. */
function pickThree(windows, length) {
  var picks = [], days = [];
  windows.forEach(function (w) {
    if (picks.length < 3 && days.indexOf(w.key) < 0) { days.push(w.key); picks.push({ key: w.key, start: w.start }); }
  });
  var step = Math.max(length, 120);
  windows.forEach(function (w) {
    for (var s = w.start + step; s + length <= w.end && picks.length < 3; s += step) {
      if (!picks.some(function (p) { return p.key === w.key && Math.abs(p.start - s) < length; })) picks.push({ key: w.key, start: s });
    }
  });
  return picks.sort(function (a, b) { return a.key === b.key ? a.start - b.start : a.key < b.key ? -1 : 1; });
}

function replyText(purpose, times, language) {
  var he = language === 'hebrew';
  var said = times.map(function (t) { return sayTime(t, he); });
  if (purpose === 'accept') return he ? 'מעולה, נתראה ' + said[0] + '.' : 'Works for me, see you ' + said[0] + '.';
  if (purpose === 'decline') return he ? 'תודה על ההזמנה, אבל לא אוכל להגיע.' : "Thanks for asking, but I can't make it.";
  var opening = he ? 'תודה! לצערי השעה הזאת כבר תפוסה אצלי.' : "Thanks! I'm already booked then.";
  if (!said.length) return opening + (he ? ' אפשר למצוא זמן אחר?' : ' Could we find another time?');
  var last = said.pop();
  var list = said.length ? said.join(', ') + (he ? ' או ' : ' or ') + last : last;
  return opening + (he ? ' אולי אחד מאלה מתאים: ' : ' Would one of these work: ') + list + '?';
}

function sayTime(t, he) {
  var p = t.key.split('-').map(Number);
  var weekday = new Date(Date.UTC(p[0], p[1] - 1, p[2])).getUTCDay();
  var names = he ? ['יום ראשון', 'יום שני', 'יום שלישי', 'יום רביעי', 'יום חמישי', 'יום שישי', 'שבת']
    : ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
  var time = Math.floor(t.start / 60) + ':' + ('0' + t.start % 60).slice(-2);
  return names[weekday] + ' ' + p[2] + '/' + p[1] + (he ? ' ב-' : ' at ') + time;
}

function addressOf(from) {
  var m = String(from || '').match(/<([^<>\s]+@[^<>\s]+)>\s*$/) || String(from || '').match(/([^<>\s"]+@[^<>\s"]+)/);
  return m ? m[1].toLowerCase() : '';
}
function nameOf(from) {
  var name = String(from || '').replace(/<[^>]*>\s*$/, '').replace(/"/g, '').trim();
  return name && name.indexOf('@') < 0 ? name : null;
}
function isRobot(address) {
  return /^(?:no-?reply|do-?not-?reply|donotreply|notifications?|alerts?|news|newsletter|info|support|billing|mailer-daemon|postmaster|bounces?|updates?|marketing|calendar-notification)(?:[+.\-_@]|$)/.test(address);
}

/** Only the new words: no quoted earlier emails, no signature. */
function newText(body) {
  var lines = String(body || '').replace(/\r/g, '').replace(/[\u200E\u200F\u202A-\u202E\u2066-\u2069\uFEFF]/g, '')
    .replace(/[\u202F\u00A0]/g, ' ').split('\n');
  var kept = [];
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i], pair = line + ' ' + (lines[i + 1] || '');
    if (/^\s*>/.test(line) || /^--\s*$/.test(line) || /^_{10,}/.test(line) || /^-+\s*(?:original|forwarded) message/i.test(line)) break;
    if (/^\s*On .{5,200}wrote:\s*$/.test(line) || /^\s*On .{5,200}wrote:\s*$/.test(pair)) break;
    if (/^\s*(?:בתאריך|ב-?יום).{5,200}(?:מאת|כתב\/ה|כתבה?|כותב).*:\s*$/.test(line) || /<[^<>\s]+@[^<>\s]+>.{0,20}:\s*$/.test(line)) break;
    kept.push(line);
  }
  return kept.join('\n').trim();
}

/**
 * The day, time and topic of an email, in English or Hebrew. The same rules as the app's MessageParser.swift.
 * "asks" means it reads like someone suggesting a meeting, not just mentioning a time.
 */
function readMessage(subject, body, sentKey, sender) {
  var words = newText(body);
  var cleanSubject = String(subject || '').replace(/^(?:\s*(?:re|fwd?|השב|הועבר)\s*:)+/i, '').trim();
  var isReply = cleanSubject !== String(subject || '').trim();
  var found = parse(words, sentKey);
  // "Subject: Coffee tomorrow at 5?" with an almost empty email. Not on replies, where the subject is old news.
  if (!isReply && (found.dayKey === null || found.minute === null)) {
    var whole = parse(cleanSubject + '\n' + words, sentKey);
    if (whole.dayKey !== null && whole.minute !== null) found = whole;
  }
  var topicText = ((isReply ? '' : cleanSubject + '\n') + words).toLowerCase();
  var topic = topicOf(topicText);
  var he = languageOf(words || cleanSubject) === 'hebrew';
  var title = he ? topic.he : topic.en;
  if (topic.withPerson && sender) title += (he ? ' עם ' : ' with ') + sender;
  return {
    kind: kindOf(words.toLowerCase()), title: title, hint: topic.hint, language: he ? 'hebrew' : 'english',
    dayKey: found.dayKey, minute: found.minute, duration: found.duration, isAmbiguous: found.isAmbiguous,
    isClear: found.dayKey !== null && found.minute !== null,
    asks: topic !== MEETING || ASKS.test(topicText), quote: oneLine(words).slice(0, 200)
  };
}

var ASKS = /\b(?:meet|meeting|catch up|get together|hang out|come over|join (?:me|us)|see you|are you (?:free|around|available)|available|does .{1,40} work|works? for (?:you|me)|can (?:we|you)|could (?:we|you)|shall we|let's|want to|would you like)\b|פגישה|להיפגש|ניפגש|נפגש|נתראה|לבוא|תבוא|תבואי|פנוי|פנויה|מתאים|אפשר|בא לך|רוצה/;

var MEETING = { en: 'Meeting', he: 'פגישה', hint: 'meeting', withPerson: true };
var TOPICS = [
  [/\b(?:exam|test|quiz|midterm)\b|מבחן|בוחן|בגרות/, 'Test', 'מבחן', 'test', false],
  [/\binterview\b|ראיון/, 'Interview', 'ראיון', 'appointment', false],
  [/\bdentist\b|רופא שיניים|רופאת שיניים|שיננית/, 'Dentist', 'רופא שיניים', 'appointment', false],
  [/\b(?:doctor|appointment)\b|רופא|תור ל/, 'Doctor', 'רופא', 'appointment', false],
  [/\bbirthday\b|יום הולדת/, 'Birthday', 'יום הולדת', 'social', false],
  [/\bparty\b|מסיבה/, 'Party', 'מסיבה', 'social', false],
  [/\bcoffee\b|קפה/, 'Coffee', 'קפה', 'social', true],
  [/\bbreakfast\b|ארוחת בוקר/, 'Breakfast', 'ארוחת בוקר', 'social', true],
  [/\blunch\b|ארוחת צהריים/, 'Lunch', 'ארוחת צהריים', 'social', true],
  [/\bdinner\b|ארוחת ערב/, 'Dinner', 'ארוחת ערב', 'social', true],
  [/\b(?:movie|cinema)\b|סרט/, 'Movie', 'סרט', 'social', true],
  [/\b(?:class|lesson|lecture)\b|שיעור|הרצאה/, 'Lesson', 'שיעור', 'meeting', false],
  [/\bworkshop\b|סדנה|סדנא/, 'Workshop', 'סדנה', 'meeting', false],
  [/\b(?:call|zoom|phone)\b|שיחה|זום|טלפון/, 'Call', 'שיחה', 'meeting', true]
].map(function (t) { return { pattern: t[0], en: t[1], he: t[2], hint: t[3], withPerson: t[4] }; });

function topicOf(text) { return TOPICS.filter(function (t) { return t.pattern.test(text); })[0] || MEETING; }

function languageOf(text) {
  var hebrew = (text.match(/[\u05D0-\u05EA]/g) || []).length, latin = (text.match(/[a-z]/gi) || []).length;
  return hebrew > 0 && hebrew * 2 >= latin ? 'hebrew' : 'english';
}

function kindOf(text) {
  var t = text.replace(/’/g, "'");
  if (/\b(?:cancel|cancell?ed|cancell?ing|call(?:ing)? (?:it )?off|(?:can't|cant|cannot|won't|wont) (?:make it|come))\b/.test(t) ||
      /(?:לבטל|מבוטל|מבוטלת|מבטל|מבטלת|בוטל|בוטלה|לא (?:אוכל|יכול|יכולה|אצליח) להגיע)/.test(t)) return 'cancel';
  if (/\b(?:reschedul\w*|postpone\w*|move (?:it|our|the|this)|push (?:it|our|the)|instead)\b/.test(t) ||
      /(?:להזיז|לדחות|להקדים|נזיז|נדחה|נקדים|במקום)/.test(t)) return 'move';
  return 'invite';
}

function parse(input, sentKey) {
  var text = input.toLowerCase();
  ['good morning', 'good evening', 'good afternoon', 'good night', 'בוקר טוב', 'ערב טוב', 'לילה טוב'].forEach(function (g) {
    text = text.split(g).join(' ');
  });
  var isMove = kindOf(text) === 'move';
  var work = { text: text };
  var duration = durationIn(work);
  var times = timesFrom(work, [/(?:\bat |בשעה )(\d{1,2})\.(\d{2})(?![\d./])/g]);
  var days = daysIn(work, sentKey);
  var notACount = '(?![\\d:/%]|\\.\\d| ?(?:people|persons|min|hour|day|week|month|k\\b|\\$|₪))';
  times = times.concat(timesFrom(work, [
    /(?<![\d:./+])(\d{1,2}):(\d{2})(?![\d:]) ?(am\b|pm\b)?/g,
    /(?<![\d:./+])(\d{1,2})() ?(am|pm|a\.m\.|p\.m\.)(?!\p{L})/gu,
    new RegExp('\\b(?:at|around|by' + (isMove ? '|to' : '') + ') (\\d{1,2})()()' + notACount, 'g'),
    new RegExp('(?<!\\p{L})בשעה -?(\\d{1,2})()()' + notACount, 'gu'),
    /(?<!\p{L})[בל]-?(\d{1,2})()()(?![\d:/]|\.\d)(?= *(?:[?!.,\n]|$|בערב|בבוקר|אחה|אחר|בצהריים|בלילה))/gu
  ])).sort(function (a, b) { return a.at - b.at; });

  var day = isMove ? days[days.length - 1] : days[0];
  var time = isMove ? times[times.length - 1] : times[0];
  if (!isMove && duration === null && times.length >= 2) {
    var gap = work.text.slice(times[0].at + times[0].length, times[1].at).trim();
    if (['-', '–', '—', 'to', 'until', 'till', 'עד', 'עד ה', 'עד-'].indexOf(gap) >= 0) {
      var length = times[1].minute - times[0].minute;
      duration = length > 0 ? length : length + 1440;
    }
  }
  return {
    dayKey: day ? day.key : null, minute: time ? time.minute : null, isAmbiguous: time ? time.isAmbiguous : false,
    duration: Math.min(Math.max(duration === null ? 60 : duration, 5), 720)
  };
}

/** Calls body for each match, then blanks the matches out (same length, so positions stay comparable). */
function each(pattern, work, body) {
  work.text = work.text.replace(pattern, function () {
    var args = Array.prototype.slice.call(arguments);
    if (typeof args[args.length - 1] === 'object') args.pop();
    args.pop();
    var at = args.pop();
    body(args.map(function (g) { return g || ''; }), at);
    return new Array(args[0].length + 1).join(' ');
  });
}

function addDays(key, days) {
  var p = key.split('-').map(Number);
  return new Date(Date.UTC(p[0], p[1] - 1, p[2] + days)).toISOString().slice(0, 10);
}

/** Null for days that don't exist (31 February). No year said: the next time that date comes around. */
function resolveDay(year, month, day, sentKey) {
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  function key(y) { return y + '-' + ('0' + month).slice(-2) + '-' + ('0' + day).slice(-2); }
  function valid(k) { return addDays(k, 0) === k ? k : null; }
  if (year) return valid(key(year));
  var y = Number(sentKey.slice(0, 4));
  return valid(key(y) < sentKey ? key(y + 1) : key(y));
}

function daysIn(work, sentKey) {
  var found = [];
  function date(year, month, day, at) {
    var key = resolveDay(year, month, day, sentKey);
    if (key) found.push({ at: at, key: key });
  }
  function ahead(days, at) { found.push({ at: at, key: addDays(sentKey, days) }); }

  each(/(?<!\d)(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)/g, work, function (g, at) { date(Number(g[1]), Number(g[2]), Number(g[3]), at); });
  each(/(?<![\d./:])(\d{1,2})[/.](\d{1,2})(?:[/.](\d{4}|\d{2}))?(?![\d/:])/g, work, function (g, at) {
    var y = Number(g[3]) || null;
    date(y && y < 100 ? y + 2000 : y, Number(g[2]), Number(g[1]), at);
  });
  var month = '(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)';
  function number(name) { return ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'].indexOf(name.slice(0, 3)) + 1; }
  each(new RegExp('\\b(\\d{1,2})(?:st|nd|rd|th)?(?: of)? ' + month + '\\b\\.?(?:,? (\\d{4}))?', 'g'), work, function (g, at) {
    date(Number(g[3]) || null, number(g[2]), Number(g[1]), at);
  });
  each(new RegExp('\\b' + month + '\\.? (\\d{1,2})(?:st|nd|rd|th)?\\b(?![:.]\\d)(?:,? (\\d{4}))?', 'g'), work, function (g, at) {
    date(Number(g[3]) || null, number(g[1]), Number(g[2]), at);
  });
  var heMonths = ['ינואר', 'פברואר', 'מרץ', 'אפריל', 'מאי', 'יוני', 'יולי', 'אוגוסט', 'ספטמבר', 'אוקטובר', 'נובמבר', 'דצמבר'];
  each(new RegExp('(?<!\\d)(\\d{1,2}) [בל]?(' + heMonths.join('|') + ')(?: (\\d{4}))?', 'g'), work, function (g, at) {
    date(Number(g[3]) || null, heMonths.indexOf(g[2]) + 1, Number(g[1]), at);
  });

  each(/\bday after tomorrow\b|מחרתיים/g, work, function (_, at) { ahead(2, at); });
  each(/\btomorrow\b|(?<!\p{L})[ולמ]?מחר(?!\p{L})/gu, work, function (_, at) { ahead(1, at); });
  each(/\b(?:today|tonight|this evening)\b|(?<!\p{L})(?:היום|הערב|הלילה)(?!\p{L})/gu, work, function (_, at) { ahead(0, at); });

  var names = { sun: 0, mon: 1, tue: 2, wed: 3, thu: 4, fri: 5, sat: 6, 'ראשון': 0, 'שני': 1, 'שלישי': 2, 'רביעי': 3,
    'חמישי': 4, 'שישי': 5, 'שבת': 6, 'א': 0, 'ב': 1, 'ג': 2, 'ד': 3, 'ה': 4, 'ו': 5 };
  var today = new Date(sentKey + 'T00:00:00Z').getUTCDay();
  function weekday(name, next, at) {
    var days = (names[name] - today + 7) % 7;
    ahead(next && days === 0 ? 7 : days, at);
  }
  each(/\b(next )?(sunday|monday|tuesday|wednesday|thursday|friday|saturday|mon|tues?|wed|thu(?:rs?)?|fri)\b/g, work, function (g, at) {
    weekday(g[2].slice(0, 3), !!g[1], at);
  });
  each(/(?<!\p{L})[בלמהו]?יום (ראשון|שני|שלישי|רביעי|חמישי|שישי|שבת|[אבגדהו](?=['׳]|\s|$|[?.,!]))['׳]?( הבא)?/gu, work, function (g, at) {
    weekday(g[1], !!g[2], at);
  });
  each(/(?<!\p{L})[בל](שלישי|רביעי|חמישי|שישי|שבת)(?!\p{L})( הבאה?)?/gu, work, function (g, at) { weekday(g[1], !!g[2], at); });
  return found.sort(function (a, b) { return a.at - b.at; });
}

function timesFrom(work, patterns) {
  var part = 'unsaid';
  if (/\bmorning\b|בבוקר|breakfast/.test(work.text)) part = 'morning';
  if (/\b(?:tonight|evening|afternoon|night|dinner)\b|בערב|הערב|ארוחת ערב|אחה|אחר הצהריים|בלילה|הלילה/.test(work.text)) part = 'evening';
  var found = [];
  patterns.forEach(function (pattern) {
    each(pattern, work, function (g, at) {
      var hour = Number(g[1]), minute = Number(g[2]) || 0, suffix = (g[3] || '').replace(/\./g, ''), ambiguous = false;
      if (hour > 23 || minute > 59) return;
      if (suffix === 'pm') { if (hour < 12) hour += 12; }
      else if (suffix === 'am') { if (hour === 12) hour = 0; }
      else if (hour >= 1 && hour <= 11 && !(g[2] && g[1][0] === '0')) {
        if (part === 'evening') hour += 12;
        else if (part === 'unsaid') {
          if (hour <= 7) { ambiguous = hour >= 6; hour += 12; } else ambiguous = !g[2];
        }
      }
      found.push({ at: at, length: g[0].length, minute: hour * 60 + minute, isAmbiguous: ambiguous });
    });
  });
  return found;
}

function durationIn(work) {
  var minutes = null;
  function set(value) { if (minutes === null && value) minutes = value; }
  each(/\bfor (?:an|one|1) hour and a half\b|שעה וחצי/g, work, function () { set(90); });
  each(/\b(?:for )?half an hour\b|חצי שעה/g, work, function () { set(30); });
  each(/שעתיים/g, work, function () { set(120); });
  each(/\bfor (\d+(?:\.\d+)?|an|a|one|two|three) (?:hours?|hrs?)\b/g, work, function (g) {
    set(Math.floor((Number(g[1]) || { two: 2, three: 3 }[g[1]] || 1) * 60));
  });
  each(/\bfor (\d{1,3}) ?(?:minutes?|mins?)\b|(\d{1,3}) דקות/g, work, function (g) { set(Number(g[1]) || Number(g[2])); });
  return minutes;
}
