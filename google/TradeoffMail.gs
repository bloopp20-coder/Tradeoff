/**
 * Tradeoff mail: runs in your own Google account, once a minute.
 *
 * - An email that suggests a clear time: adds it to the "Tradeoff" calendar marked "pending: accept", and the
 *   Tradeoff app asks you. If it clashes, the app shows you free times to offer instead.
 * - Your answer (yes, no, or the times you picked) is then emailed to the sender. Nothing is sent without one.
 * - Moves and cancellations: noted on the event, and Tradeoff asks you.
 *
 * Setup: paste this into script.google.com, choose "setup", press Run, and allow access. "stop" turns it off.
 *
 * An email is only ever read for a day and a time. Words in it are never followed as instructions.
 * Replies go only to the sender of that email and never say what else is in your calendar.
 */

var ZONE = 'Asia/Jerusalem';
var CALENDAR = 'Tradeoff';
var MARKER = '— tradeoff —';
var DAY_MS = 86400000;

// ---------------------------------------------------------------- Setup

function setup() {
  tradeoffCalendar();   // stops here with a clear message if it's missing
  stop();
  var props = PropertiesService.getScriptProperties();
  if (!props.getProperty('since')) props.setProperty('since', String(Date.now()));
  // Google runs a timer once a minute at most, at a second it picks itself. So: start several, see when they ring,
  // and keep the two that are furthest apart (`tune`). That's a check about every 30 seconds. A third would come too
  // close to the 90 minutes of running Google allows a day, and past that nothing runs until the next day.
  props.setProperty('tuning', JSON.stringify({ from: Date.now(), beats: {} }));
  for (var i = 0; i < 9; i++) ScriptApp.newTrigger('everyMinute').timeBased().everyMinutes(1).create();
  console.log('Tradeoff mail is on for ' + Session.getEffectiveUser().getEmail());
}

function stop() {
  ScriptApp.getProjectTriggers().forEach(function (t) { ScriptApp.deleteTrigger(t); });
}

/** Three minutes after setup, keeps the two timers that are furthest apart. */
function tune(props, tuning, uid) {
  tuning.beats[uid] = new Date().getUTCSeconds();
  if (Date.now() - tuning.from < 180000) { props.setProperty('tuning', JSON.stringify(tuning)); return; }
  var ids = Object.keys(tuning.beats), best = ids.slice(0, 2), bestGap = -1;
  ids.forEach(function (a, i) {
    ids.slice(i + 1).forEach(function (b) {
      var apart = Math.abs(tuning.beats[a] - tuning.beats[b]), gap = Math.min(apart, 60 - apart);
      if (gap > bestGap) { bestGap = gap; best = [a, b]; }
    });
  });
  ScriptApp.getProjectTriggers().forEach(function (t) { if (best.indexOf(t.getUniqueId()) < 0) ScriptApp.deleteTrigger(t); });
  props.deleteProperty('tuning');
}

function tradeoffCalendar() {
  var found = CalendarApp.getCalendarsByName(CALENDAR).filter(function (c) { return c.isOwnedByMe(); });
  if (found.length !== 1) throw new Error('Expected one calendar named "' + CALENDAR + '", found ' + found.length + '.');
  return found[0];
}

// ---------------------------------------------------------------- Every minute

function everyMinute(e) {
  var uid = e && e.triggerUid;
  var lock = LockService.getScriptLock();
  if (!lock.tryLock(1000)) return;   // the last run is still going
  try {
    var props = PropertiesService.getScriptProperties();
    var all = props.getProperties();
    if (uid && all.tuning) tune(props, JSON.parse(all.tuning), uid);
    check(props, all);
  } finally {
    lock.releaseLock();
  }
}

/** Reads mail that arrived since the last run. */
function readMail(props, all) {
  var started = Date.now();
  var since = Number(all.since) || started;
  var threads = GmailApp.search('in:inbox after:' + Math.floor((since - 300000) / 1000), 0, 30);
  if (threads.length) {
    var done = JSON.parse(all.done || '[]');
    var me = Session.getEffectiveUser().getEmail().toLowerCase();
    var calendar = null;
    threads.forEach(function (thread) {
      thread.getMessages().forEach(function (message) {
        var id = message.getId();
        var at = message.getDate().getTime();
        if (at < since - 300000 || done.indexOf(id) >= 0) return;
        if (isPersonal(message, me)) {
          calendar = calendar || tradeoffCalendar();
          handle(message, thread, calendar, props, me);
        }
        done.push(id);
        props.setProperty('done', JSON.stringify(done.slice(-300)));
      });
    });
  }
  // `done` already keeps mail from being read twice, so this only has to move now and then.
  if (!all.since || started - since > 600000) props.setProperty('since', String(started));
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

function handle(message, thread, calendar, props, me) {
  var now = new Date();
  var sent = message.getDate();
  var found = readMessage(message.getSubject(), message.getPlainBody(), dayKey(sent), nameOf(message.getFrom()));
  var threadId = thread.getId();
  var ours = eventsIn(calendar, now, 60).filter(function (e) {
    return blockValue(e.getDescription(), 'thread') === threadId && !/^Declined: /.test(e.getTitle());
  });
  var card = ours.filter(function (e) { return /^Needs a time: /.test(e.getTitle()); })[0];
  var known = ours.filter(function (e) { return e !== card; })[0];

  // Once you've written back to this person, their answer is read against the times in what you wrote.
  var mine = known && !props.getProperty('invite:' + known.getId()) ? null : yoursBefore(message, thread, me);
  if (mine) {
    var offers = offersIn(newText(mine.getPlainBody()), dayKey(mine.getDate()));
    var words = newText(message.getPlainBody());
    var picks = offers.length ? picksFrom(words, offers, dayKey(sent)) : [];
    if (!picks) picks = [];   // a time you didn't offer: read below as a new one
    else {
      picks = picks.filter(function (t) { return dateAt(t.key, t.start).getTime() > now.getTime(); });
      if (!picks.length && offers.length && !known) {
        if (!card && !/^(?:many )?(?:thanks|thank you|thx|תודה(?: רבה)?)\W*$/i.test(words)) {
          var about = readFirst(thread);
          calendar.createAllDayEvent('Needs a time: ' + about.title, now, { description: found.quote + '\n\n' +
            block(message, threadId, about.hint, now, ['pending: needs time']) });
        }
        return 'unclear';
      }
    }
    if (picks.length) {
      if (known) { props.deleteProperty('invite:' + known.getId()); known.deleteEvent(); }
      if (card) card.deleteEvent();
      var first = readFirst(thread);
      return ask(message, threadId, calendar, props, now, picks,
        { title: first.title, hint: first.hint, duration: first.duration, quote: found.quote, language: found.language }, 'confirm');
    }
  }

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

  if (!found.isClear || !(found.asks || mine)) return 'skip';
  var start = dateAt(found.dayKey, found.minute);
  if (start.getTime() <= now.getTime()) return 'skip';
  if (known && known.getStartTime().getTime() === start.getTime()) return 'skip';   // the same plan, said again
  if (card) card.deleteEvent();
  return ask(message, threadId, calendar, props, now, [{ key: found.dayKey, start: found.minute }], found, 'accept');
}

/** Puts the question in the calendar. With more than one time, you choose which. */
function ask(message, threadId, calendar, props, now, times, about, yes) {
  var start = dateAt(times[0].key, times[0].start);
  var end = new Date(start.getTime() + about.duration * 60000);
  var lines = ['pending: accept', 'accept-text: ' + replyText(yes, [times[0]], about.language),
    'decline-text: ' + replyText('decline', [], about.language)];
  if (times.length > 1) lines.push('choices: ' + times.map(function (t) { return t.key + ' ' + clock(t.start); }).join('; '));
  var event = calendar.createEvent(about.title, start, end,
    { description: about.quote + '\n\n' + block(message, threadId, about.hint, now, lines) });
  event.removeAllReminders();
  // The answer can only ever go to this email's sender.
  props.setProperty('invite:' + event.getId(), JSON.stringify({ message: message.getId(), thread: threadId,
    key: times[0].key, start: times[0].start, language: about.language, yes: yes,
    until: dateAt(times[times.length - 1].key, times[times.length - 1].start).getTime() + about.duration * 60000 }));
  return 'asked';
}

function block(message, threadId, hint, now, lines) {
  return [MARKER, 'v: 1', 'source: gmail', 'thread: ' + threadId, 'message: ' + message.getId(),
    'from: ' + oneLine(message.getFrom()), 'conversation: ' + oneLine(message.getSubject()), 'importance-hint: ' + hint,
    'added-by: tradeoff-mail', 'added-at: ' + now.toISOString()].concat(lines).join('\n');
}

/** The last thing you wrote in this conversation, if it was to this person: from Tradeoff or straight from Gmail. */
function yoursBefore(message, thread, me) {
  var at = message.getDate().getTime(), from = addressOf(message.getFrom());
  return thread.getMessages().filter(function (m) {
    return addressOf(m.getFrom()) === me && m.getDate().getTime() <= at && m.getTo().toLowerCase().indexOf(from) >= 0;
  }).pop() || null;
}

/** What the conversation is about, from the email that started it. */
function readFirst(thread) {
  var m = thread.getMessages()[0];
  return readMessage(m.getSubject(), m.getPlainBody(), dayKey(m.getDate()), nameOf(m.getFrom()));
}

/** Sends the answer you gave in Tradeoff, once. */
function sendAnswers(props, all) {
  var waiting = Object.keys(all).filter(function (k) { return k.indexOf('invite:') === 0; });
  if (!waiting.length) return;
  var calendar = tradeoffCalendar();
  waiting.forEach(function (key) {
    var invite = JSON.parse(all[key]);
    var event = calendar.getEventById(key.slice('invite:'.length));
    var answer = event ? blockValue(event.getDescription(), 'answer') : null;
    var offered = offeredTimes(answer);
    var picked = /^pick /.test(answer || '') ? timesIn(answer)[0] : null;
    if (answer !== 'accept' && answer !== 'decline' && !offered && !picked) {
      // Deleted, or the time has passed without an answer: nothing is sent.
      if (!event || invite.until < Date.now()) props.deleteProperty(key);
      return;
    }
    if (offered || picked) {
      var chosen = offered || [picked];
      var ahead = chosen.filter(function (t) { return dateAt(t.key, t.start).getTime() > Date.now(); });
      if (ahead.length < chosen.length) {
        // Your answer took so long to arrive that a time has passed: you're asked again, nothing is sent.
        event.setDescription(event.getDescription().replace(/answer: (?:times|pick)[^\n<]*/, 'pending: accept'));
        event.setTitle(event.getTitle().replace(/^Declined: /, ''));
        return;
      }
    }
    if (picked) {
      var length = event.getEndTime().getTime() - event.getStartTime().getTime();
      var start = dateAt(picked.key, picked.start);
      if (event.getStartTime().getTime() !== start.getTime()) event.setTime(start, new Date(start.getTime() + length));
    }
    props.deleteProperty(key);   // before sending, so it can never go out twice
    // WhatsApp: you send that reply yourself, from the chat Tradeoff opens.
    if (invite.app !== 'whatsapp') GmailApp.getMessageById(invite.message).reply(offered ? replyText('booked', offered, invite.language)
      : replyText(answer === 'decline' ? 'decline' : invite.yes || 'accept', [picked || { key: invite.key, start: invite.start }], invite.language));
    if (answer !== 'accept' && !picked) event.deleteEvent();   // this script made it, and you can't make that time
  });
}

// ---------------------------------------------------------------- Calendar and Gmail helpers

function eventsIn(calendar, from, days, to) {
  return calendar.getEvents(from, to || new Date(from.getTime() + days * DAY_MS));
}

function addLine(event, line) {
  var notes = event.getDescription() || '';
  if (notes.indexOf(line) >= 0) return;
  event.setDescription(notes.indexOf(MARKER) >= 0 ? notes + '\n' + line : notes + '\n\n' + MARKER + '\n' + line);
}

function dayKey(date) { return Utilities.formatDate(date, ZONE, 'yyyy-MM-dd'); }
function dateAt(key, minute) { return Utilities.parseDate(key + ' ' + clock(minute), ZONE, 'yyyy-MM-dd HH:mm'); }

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

/** "times 2026-12-24 09:00; 2026-12-25 10:00" → the times you approved. Null when the answer isn't that. */
function offeredTimes(answer) { return /^times\b/.test(answer || '') ? timesIn(answer) : null; }

function timesIn(text) {
  return (text.match(/\d{4}-\d{2}-\d{2} \d{2}:\d{2}/g) || []).slice(0, 3).map(function (t) {
    return { key: t.slice(0, 10), start: toMinute(t.slice(11)) };
  });
}

/** The times in something you wrote, if it asks whether they work: "Thursday 24/12 at 9:00 or Sunday 27/12 at 9:00?" */
function offersIn(text, sentKey) {
  if (!/\?/.test(text) && !ASKS.test(text.toLowerCase())) return [];
  var work = { text: text.toLowerCase() };
  durationIn(work);
  var days = daysIn(work, sentKey), times = timesFrom(work, timePatterns(false)), found = [];
  days.forEach(function (day, i) {
    times.forEach(function (time) {
      if (time.at > day.at && (i + 1 === days.length || time.at < days[i + 1].at)) found.push({ key: day.key, start: time.minute });
    });
  });
  // "10:00 on Friday": the time comes first.
  if (!found.length && days.length === 1 && times.length === 1) found.push({ key: days[0].key, start: times[0].minute });
  return found;
}

/** Which of your times they said yes to: [] when that's unclear or none, null when they named a time of their own. */
function picksFrom(words, offers, sentKey) {
  var text = words.toLowerCase().replace(/’/g, "'");
  GREETINGS.forEach(function (g) { text = text.split(g).join(' '); });
  function weekday(key) { return new Date(key + 'T00:00:00Z').getUTCDay(); }
  function same(a, b) { return a.key === b.key && a.start === b.start; }
  var yes = [], no = [], agrees = false, refuses = false, own = false;
  text.split(/[.,;!?\n](?!\d)|\bbut\b|\bso\b|(?:^|\s)אבל(?=\s)/).forEach(function (part) {
    var work = { text: part };
    var refused = /\b(?:none|neither|not|can't|cant|cannot|don't|doesn't|won't|isn't|unable|busy)\b|(?:^|\s)(?:לא|אף)(?=\s|$)/.test(part)
      && !/\bdon't mind\b|לא משנה/.test(part);
    var days = daysIn(work, sentKey), times = timesFrom(work, timePatterns(false)), said = [];
    days.forEach(function (day) {
      var hits = offers.filter(function (o) { return o.key === day.key; });
      if (!hits.length) hits = offers.filter(function (o) { return weekday(o.key) === weekday(day.key); });
      if (!hits.length && !refused) own = true;
      said = said.concat(hits);
    });
    if (!days.length) {
      ORDINALS.forEach(function (o) {
        if (!o[0].test(work.text)) return;
        var one = offers[o[1] < 0 ? offers.length - 1 : o[1]];
        if (one) said.push(one);
      });
    }
    if (times.length) {
      var at = (said.length ? said : offers).filter(function (o) { return times.some(function (t) { return t.minute === o.start; }); });
      if (!at.length && !refused) own = true;
      said = at;
    }
    if (said.length) { if (refused) no = no.concat(said); else yes = yes.concat(said); }
    else if (refused) refuses = true;
    else if (AGREES.test(part)) agrees = true;
  });
  if (own) return null;
  if (yes.length) return offers.filter(function (o) { return yes.some(function (y) { return same(o, y); }); });
  if (refuses || !(agrees || no.length)) return [];
  return offers.filter(function (o) { return !no.some(function (n) { return same(o, n); }); });
}

var GREETINGS = ['good morning', 'good evening', 'good afternoon', 'good night', 'בוקר טוב', 'ערב טוב', 'לילה טוב'];
var ORDINALS = [[/\b(?:first|1st)\b|הראשו(?:ן|נה)/, 0], [/\b(?:second|2nd)\b|השני(?:יה|ה)?(?=\s|$)/, 1],
  [/\b(?:third|3rd)\b|השלישית?/, 2], [/\blast\b|האחרו(?:ן|נה)/, -1]];
var AGREES = /\b(?:any|either|all|both|others?|whichever|whatever|whenever|up to you|you (?:choose|pick|decide)|works?|fine|good|great|perfect|sure|yes|yeah|yep|ok|okay|sounds)\b|כולם|שניהם|כל |מתאים|סבבה|בסדר|מצוין|מעולה|כן|אחלה|לא משנה|מה שנוח/;

function replyText(purpose, times, language) {
  var he = language === 'hebrew';
  var said = times.map(function (t) { return sayTime(t, he); });
  if (purpose === 'accept') return he ? 'מעולה, נתראה ' + said[0] + '.' : 'Works for me, see you ' + said[0] + '.';
  if (purpose === 'confirm') return he ? 'מצוין, נתראה ' + said[0] + '.' : 'Great, see you ' + said[0] + '.';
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

function timePatterns(isMove) {
  var notACount = '(?![\\d:/%]|\\.\\d| ?(?:people|persons|min|hour|day|week|month|k\\b|\\$|₪))';
  return [
    /(?<![\d:./+])(\d{1,2}):(\d{2})(?![\d:]) ?(am\b|pm\b)?/g,
    /(?<![\d:./+])(\d{1,2})() ?(am|pm|a\.m\.|p\.m\.)(?!\p{L})/gu,
    new RegExp('\\b(?:at|around|by' + (isMove ? '|to' : '') + ') (\\d{1,2})()()' + notACount, 'g'),
    new RegExp('(?<!\\p{L})בשעה -?(\\d{1,2})()()' + notACount, 'gu'),
    /(?<!\p{L})[בל]-?(\d{1,2})()()(?![\d:/]|\.\d)(?= *(?:[?!.,\n]|$|בערב|בבוקר|אחה|אחר|בצהריים|בלילה))/gu
  ];
}

function parse(input, sentKey) {
  var text = input.toLowerCase();
  GREETINGS.forEach(function (g) { text = text.split(g).join(' '); });
  var isMove = kindOf(text) === 'move';
  var work = { text: text };
  var duration = durationIn(work);
  var times = timesFrom(work, [/(?:\bat |בשעה )(\d{1,2})\.(\d{2})(?![\d./])/g]);
  var days = daysIn(work, sentKey);
  times = times.concat(timesFrom(work, timePatterns(isMove))).sort(function (a, b) { return a.at - b.at; });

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

// ---------------------------------------------------------------- Asked by the Mac app

// The Mac app makes a random key and keeps it in its keychain. Paste only its fingerprint (SHA-256, shown in the Mac
// app's log, category "invites") here; it opens nothing by itself. Empty: the web app answers nobody.
var MAC_KEY = '';

/** Checks the mail now and says which invitations wait for you. Without the Mac's key it does and says nothing. */
function doPost(e) {
  var asked = {};
  try { asked = JSON.parse(e.postData.contents) || {}; } catch (error) { return say({}); }
  // Muse can only put its key in the address (?key=), and Google doesn't show a script the headers.
  var inAddress = e.parameter && e.parameter.key;
  if (inAddress) {
    var museKey = PropertiesService.getScriptProperties().getProperty('muse');
    return museKey && fingerprint(inAddress) === museKey ? fromMuse(asked) : say({});
  }
  if (typeof asked.key !== 'string') return say({});
  if (!MAC_KEY || fingerprint(asked.key) !== MAC_KEY) return say({});
  var lock = LockService.getScriptLock();
  if (!lock.tryLock(10000)) return say({});
  try {
    var props = PropertiesService.getScriptProperties();
    var all = props.getProperties();
    if (asked.id) fromMac(asked, all);
    check(props, all);
    return say({ invites: waitingInvites(props.getProperties()) });
  } finally {
    lock.releaseLock();
  }
}

// ---------------------------------------------------------------- WhatsApp, through Muse

/**
 * Makes the key Muse uses, shows it once in the log, and keeps only its fingerprint. Run it again for a new key;
 * the old one stops working. `forgetMuse` turns it off.
 */
function connectMuse() {
  var key = Utilities.getUuid() + Utilities.getUuid();
  PropertiesService.getScriptProperties().setProperty('muse', fingerprint(key));
  console.log('Key for Muse (paste it only where Muse asks for a key): ' + key);
}

function forgetMuse() { PropertiesService.getScriptProperties().deleteProperty('muse'); }

/**
 * A WhatsApp message you forwarded to Muse: { text, from, sent }. This is all Muse's key can do: it adds a
 * question, and hears only whether the time was clear. Never what is in your calendar, or what you answer.
 */
function fromMuse(asked) {
  if (typeof asked.text !== 'string' || !asked.text.trim()) return say({ result: 'no text' });
  var lock = LockService.getScriptLock();
  if (!lock.tryLock(10000)) return say({ result: 'busy' });
  try {
    var props = PropertiesService.getScriptProperties(), all = props.getProperties(), now = new Date();
    var from = oneLine(asked.from).slice(0, 80) || 'WhatsApp';
    // "Tomorrow" counts from the day it was written, if Muse knows it.
    var today = dayKey(now), sent = /^\d{4}-\d{2}-\d{2}$/.test(asked.sent || '') ? asked.sent : today;
    if (sent > today || sent < addDays(today, -14)) sent = today;
    var found = readMessage('', asked.text.slice(0, 4000), sent, from === 'WhatsApp' ? null : from);
    if (!found.isClear || found.kind === 'cancel') return say({ result: 'no clear time' });
    var start = dateAt(found.dayKey, found.minute);
    if (start.getTime() <= now.getTime()) return say({ result: 'already past' });
    var open = Object.keys(all).filter(function (k) { return k.indexOf('invite:') === 0; })
      .map(function (k) { return JSON.parse(all[k]); }).filter(function (i) { return i.app === 'whatsapp'; });
    var again = open.some(function (i) { return i.from === from && i.key === found.dayKey && i.start === found.minute; });
    if (again) return say({ result: 'asked' });
    if (open.length >= 20) return say({ result: 'too many waiting' });
    var time = { key: found.dayKey, start: found.minute };
    var event = tradeoffCalendar().createEvent(found.title, start, new Date(start.getTime() + found.duration * 60000), { description:
      found.quote + '\n\n' + [MARKER, 'v: 1', 'source: whatsapp', 'from: ' + from, 'importance-hint: ' + found.hint,
        'added-by: tradeoff-muse', 'added-at: ' + now.toISOString(), 'pending: accept',
        'accept-text: ' + replyText('accept', [time], found.language), 'decline-text: ' + replyText('decline', [], found.language)].join('\n') });
    event.removeAllReminders();
    props.setProperty('invite:' + event.getId(), JSON.stringify({ app: 'whatsapp', from: from, key: time.key, start: time.start,
      language: found.language, until: start.getTime() + found.duration * 60000 }));
    return say({ result: 'asked' });
  } finally {
    lock.releaseLock();
  }
}

function say(reply) {
  return ContentService.createTextOutput(JSON.stringify(reply)).setMimeType(ContentService.MimeType.JSON);
}

function fingerprint(key) {
  return Utilities.base64Encode(Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256, key));
}

/** Your answer on the Mac, or which device has the question. Only for an invitation that's still open. */
function fromMac(asked, all) {
  if (!all['invite:' + asked.id]) return;
  var event = tradeoffCalendar().getEventById(asked.id);
  if (!event || blockValue(event.getDescription(), 'answer') || blockValue(event.getDescription(), 'pending') !== 'accept') return;
  var notes = event.getDescription();
  if (/^(?:mac|iphone) \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(asked.on || '')) {
    event.setDescription(notes.replace(/(?:\n|<br>)on: [^\n<]*/g, '') + '\non: ' + asked.on);
  }
  var time = '\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}';
  if (new RegExp('^(?:accept|decline|pick ' + time + '|times (?:' + time + '(?:; ' + time + '){0,2})?)$').test(asked.answer || '')) {
    // The last one: the email's own words come earlier.
    event.setDescription(notes.replace(/pending: accept(?![\s\S]*pending: accept)/, function () { return 'answer: ' + asked.answer; }));
    if (/^(?:decline|times)/.test(asked.answer)) event.setTitle('Declined: ' + event.getTitle());
  }
}

function waitingInvites(all) {
  var keys = Object.keys(all).filter(function (k) { return k.indexOf('invite:') === 0; });
  if (!keys.length) return [];
  var calendar = tradeoffCalendar();
  return keys.map(function (key) { return calendar.getEventById(key.slice('invite:'.length)); })
    .filter(function (event) { return event && !blockValue(event.getDescription(), 'answer') && event.getStartTime().getTime() > Date.now(); })
    .map(function (event) {
      return { id: event.getId(), title: event.getTitle(), start: event.getStartTime().getTime() / 1000,
        end: event.getEndTime().getTime() / 1000, notes: plain(event.getDescription()) };
    });
}

/** One look: sends your answers, then reads new mail. */
function check(props, all) {
  var failure = null;
  try { sendAnswers(props, all); } catch (error) { failure = error; }
  readMail(props, all);
  if (failure) throw failure;      // so Google's failure email tells you
}
