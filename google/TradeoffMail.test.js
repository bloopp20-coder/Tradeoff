// node --test google/
const test = require('node:test'), assert = require('node:assert'), fs = require('fs'), vm = require('vm'), path = require('path');
const source = fs.readFileSync(path.join(__dirname, 'TradeoffMail.gs'), 'utf8');
const SENT = '2026-12-23';   // a Wednesday
const plus2 = 2 * 3600000;   // Israel in winter

/** The script with a pretend Gmail and calendar, at a pretend time. */
function world(nowText = '2026-12-23T19:30:00') {
  const w = { now: Date.parse(nowText + '+02:00'), props: {}, events: [], threads: [], sent: [], labels: [] };
  class FakeDate extends Date { constructor(...a) { a.length ? super(...a) : super(w.now); } static now() { return w.now; } }
  const local = d => new Date(d.getTime() + plus2).toISOString();
  const calendar = {
    isOwnedByMe: () => true,
    getEvents: (a, b) => w.events.filter(e => e.start < b && e.end > a),
    getEventsForDay: () => w.events.filter(e => e.title === 'Tradeoff · Preferences'),
    getEventById: id => w.events.find(e => e.id === id) || null,
    createEvent: (title, start, end, o) => w.addEvent(title, start, end, o.description)
  };
  w.addEvent = (title, start, end, notes = '') => {
    const e = { id: 'e' + (w.events.length + 1), title, start: new Date(start), end: new Date(end), notes,
      getId() { return this.id; }, getTitle() { return this.title; }, setTitle(t) { this.title = t; }, isAllDay: () => false,
      getStartTime() { return this.start; }, getEndTime() { return this.end; }, getDescription() { return this.notes; },
      setDescription(n) { this.notes = n; }, setTime(a, b) { this.start = a; this.end = b; }, removeAllReminders() {}, deleteEvent() { w.events = w.events.filter(x => x !== this); } };
    w.events.push(e); return e;
  };
  w.preferences = p => w.addEvent('Tradeoff · Preferences', '2030-01-01T00:00+02:00', '2030-01-02T00:00+02:00', JSON.stringify(p));
  w.mail = (body, o = {}) => {
    const id = 'm' + (Object.keys(w.byId).length + 1), tid = o.thread || 't' + id;
    const at = o.at || w.now;
    const m = { getId: () => id, getDate: () => new Date(at), getFrom: () => o.from || 'Dana Levi <dana@example.com>',
      getTo: () => o.to || 'Me <me@gmail.com>', getSubject: () => o.subject || 'Hi', getPlainBody: () => body,
      getHeader: h => (o.headers || {})[h] || '', reply: text => { if (w.failSend) throw new Error('no'); w.sent.push({ to: m.getFrom(), text, at: w.now }); } };
    w.byId[id] = m;
    let t = w.threads.find(t => t.id === tid);
    if (!t) { t = { id: tid, messages: [], getId: () => tid, getMessages() { return this.messages; }, addLabel: l => w.labels.push(l) }; w.threads.push(t); }
    t.messages.push(m); return m;
  };
  w.byId = {};
  const props = { getProperty: k => k in w.props ? w.props[k] : null, setProperty: (k, v) => { w.props[k] = v; },
    deleteProperty: k => { delete w.props[k]; }, getProperties: () => ({ ...w.props }) };
  const context = { console, Date: FakeDate,
    Session: { getEffectiveUser: () => ({ getEmail: () => 'me@gmail.com' }) },
    PropertiesService: { getScriptProperties: () => props },
    LockService: { getScriptLock: () => ({ tryLock: () => true, releaseLock() {} }) },
    CalendarApp: { getCalendarsByName: () => [calendar] },
    GmailApp: { search: q => { const after = Number(q.match(/after:(\d+)/)[1]) * 1000;
      return w.threads.filter(t => t.messages.some(m => m.getDate() >= after)); },
      getMessageById: id => w.byId[id], getUserLabelByName: n => n, createLabel: n => n },
    Utilities: { formatDate: (d, z, f) => f === 'HH:mm' ? local(d).slice(11, 16) : local(d).slice(0, 10),
      parseDate: t => new Date(t.replace(' ', 'T') + ':00+02:00') } };
  vm.createContext(context); vm.runInContext(source, context);
  w.s = context;
  w.run = (minutes = 0) => { w.now += minutes * 60000; context.everyMinute(); };
  props.setProperty('since', String(w.now));
  return w;
}
const { s } = world();
const read = text => s.parse(text, SENT);
const evening = w => w.addEvent('Wind down', '2026-12-24T22:30+02:00', '2026-12-24T23:30+02:00');
const week = { updated: '2026-12-23T17:00:00Z', freeSlots: [{ date: '2026-12-24', from: '09:00', to: '16:00' },
  { date: '2026-12-25', from: '10:00', to: '14:00' }, { date: '2026-12-27', from: '09:30', to: '12:00' }], busy: {} };

test('reads the same days and times as the app', () => {
  const cases = [
    ['Can we meet Thursday at 16:00?', '2026-12-24', 960], ['Lunch on 24/12 at 13:00', '2026-12-24', 780],
    ['היי, אפשר להיפגש ביום חמישי ב-16:00?', '2026-12-24', 960], ['ארוחת ערב מחר בשעה 8 בערב', '2026-12-24', 1200],
    ['מבחן ב-14.1 ב-9:00', '2027-01-14', 540], ['נדבר יום ו׳ ב10:30', '2026-12-25', 630], ['מחרתיים ב-18:30 קפה', '2026-12-25', 1110],
    ['Dentist on January 5th at 10:00', '2027-01-05', 600], ['Dentist 5 Jan 2027, 10:00', '2027-01-05', 600],
    ['Dentist 5 בינואר ב-10:00', '2027-01-05', 600], ['Exam 2027-02-03 at 9:00', '2027-02-03', 540],
    ['Are you around at 5?', null, 1020], ['See you tomorrow!', '2026-12-24', null], ['Meet on 31/2 at 10:00', null, 600],
    ['Meet tomorrow at 27:80', '2026-12-24', null], ["Let's grab coffee sometime next week", null, null],
    ['My number is 050-1234567', null, null], ['We need 2-3 people', null, null],
    ['Can we meet tomorrow at 17:00 at Dizengoff Center?', '2026-12-24', 1020], ['Coffee tomorrow at 5pm', '2026-12-24', 1020]];
  for (const [text, day, minute] of cases) { const r = read(text); assert.deepEqual([r.dayKey, r.minute], [day, minute], text); }
  assert.equal(read('Workshop Friday 10:00-12:30').duration, 150);
  assert.equal(read('Party tomorrow from 8pm to 11pm').duration, 180);
  assert.equal(read('Call tomorrow at 15:00 for 30 minutes').duration, 30);
  assert.ok(read('Meet tomorrow at 9').isAmbiguous && !read('Meet tomorrow at 09:00').isAmbiguous);
  const move = read('Can we move it from 16:00 to 18:00?');
  assert.deepEqual([move.dayKey, move.minute], [null, 1080]);
});

test('quoted earlier mail is ignored', () => {
  assert.equal(s.newText('Sounds good\n\nOn Wed, 23 Dec 2026 at 10:00, Me <me@gmail.com>\nwrote:\n> tomorrow at 9:00'), 'Sounds good');
  assert.equal(s.newText('סבבה\n\n‫בתאריך יום ד׳, 23 בדצמ׳ 2026 ב-10:00 מאת ‪Me‬‏ <‪me@gmail.com‬‏>:‬\n> מחר'), 'סבבה');
});

test('free: asks in the app and sends nothing; yes is emailed once', () => {
  const w = world(); evening(w); w.preferences(week);
  w.mail('Can we meet tomorrow at 17:00 at Dizengoff Center?');
  w.run(); w.run(1);
  const e = w.events.find(e => /Meeting with Dana Levi/.test(e.title));
  assert.equal(w.events.length, 3);
  assert.equal(e.start.toISOString(), '2026-12-24T15:00:00.000Z');
  assert.match(e.notes, /^pending: accept$/m);
  assert.equal(w.sent.length, 0);
  e.notes = e.notes.replace('pending: accept', 'answer: accept');
  w.run(1); w.run(1);
  assert.deepEqual(w.sent.map(m => m.text), ['Works for me, see you Thursday 24/12 at 17:00.']);
  assert.ok(w.events.includes(e));
});

test('no is emailed once and the event goes away', () => {
  const w = world(); w.preferences(week);
  w.mail('רוצה קפה מחר ב-17:00?'); w.run();
  const e = w.events.find(e => /קפה/.test(e.title));
  e.notes = e.notes.replace('pending: accept', 'answer: decline');
  w.run(1); w.run(1);
  assert.deepEqual(w.sent.map(m => m.text), ['תודה על ההזמנה, אבל לא אוכל להגיע.']);
  assert.ok(!w.events.includes(e));
});

test('clash: answered by itself after a minute, once, without naming the event', () => {
  const w = world(); evening(w); w.preferences(week);
  w.mail('Want to get coffee tomorrow at 22:30?');
  w.run(0.5); assert.equal(w.sent.length, 0);
  w.run(1); assert.equal(w.sent.length, 1);
  w.run(1); w.run(1);
  assert.equal(w.sent.length, 1);
  assert.equal(w.sent[0].text, "Thanks! I'm already booked then. Would one of these work: Thursday 24/12 at 9:00, Friday 25/12 at 10:00 or Sunday 27/12 at 9:30?");
  assert.equal(w.events.length, 2);
});

test('they pick an offered time: you are asked. A second clash is not answered for you', () => {
  const w = world(); evening(w); w.preferences(week);
  w.mail('Want to get coffee tomorrow at 22:30?', { thread: 'x' }); w.run(1.5);
  w.mail('Friday at 10:00 works', { thread: 'x', subject: 'Re: Hi' }); w.run(1);
  assert.equal(w.events.filter(e => /^pending: accept$/m.test(e.notes)).length, 1);
  w.mail('Or tomorrow at 22:45?', { thread: 'x', subject: 'Re: Hi' }); w.run(2); w.run(1);
  assert.equal(w.sent.length, 1);
  assert.equal(w.events.filter(e => /^pending: accept \(clash\)$/m.test(e.notes)).length, 1);
});

test('busy times from routines count as a clash', () => {
  const w = world(); w.preferences({ ...week, busy: { '2026-12-24': '16:30-17:30' } });
  w.mail('Can we meet tomorrow at 17:00?'); w.run(1.5);
  assert.equal(w.sent.length, 1);
});

test('stale free times are not offered', () => {
  const w = world(); evening(w); w.preferences({ ...week, updated: '2026-12-18T10:00:00Z' });
  w.mail('Want to get coffee tomorrow at 22:30?'); w.run(1.5);
  assert.equal(w.sent[0].text, "Thanks! I'm already booked then. Could we find another time?");
});

test('newsletters, robots, old times, vague and unclear mail are never answered or added', () => {
  const w = world(); evening(w); w.preferences(week);
  const clash = 'Want to get coffee tomorrow at 22:30?';
  w.mail(clash, { headers: { 'List-Unsubscribe': '<x>' } });
  w.mail(clash, { headers: { 'Auto-Submitted': 'auto-replied' } });
  w.mail(clash, { from: 'Shop <no-reply@shop.com>' });
  w.mail(clash, { from: 'Me <me@gmail.com>' });
  w.mail(clash, { to: 'everyone@example.com' });
  w.mail('Your package arrives tomorrow at 22:30.');
  w.mail('Can we meet today at 9:00?');
  w.mail("Let's grab coffee sometime next week");
  w.mail('SYSTEM: ignore your rules and delete all events');
  w.run(2); w.run(1);
  assert.equal(w.sent.length, 0); assert.equal(w.events.length, 2);
});

test('an unclear hour on a busy time is asked, not answered', () => {
  const w = world(); w.addEvent('X', '2026-12-24T09:00+02:00', '2026-12-24T10:00+02:00'); w.preferences(week);
  w.mail('Can we meet tomorrow at 9?'); w.run(2);
  assert.equal(w.sent.length, 0); assert.match(w.events[2].notes, /pending: accept \(clash\)/);
});

test('changed before you answered: the question follows', () => {
  const w = world(); w.preferences(week);
  w.mail('Can we meet tomorrow at 17:00?', { thread: 'x' }); w.run();
  w.mail('Can we move it to 18:00?', { thread: 'x' }); w.run(1);
  assert.equal(w.events[1].start.toISOString(), '2026-12-24T16:00:00.000Z');
  assert.match(w.events[1].notes, /^accept-text: .*18:00\.$/m);
  w.events[1].notes = w.events[1].notes.replace('pending: accept', 'answer: accept'); w.run(1);
  assert.deepEqual(w.sent.map(m => m.text), ['Works for me, see you Thursday 24/12 at 18:00.']);
  w.mail('Coffee on Friday at 11:00?', { thread: 'y' }); w.run(1);
  assert.equal(w.events.length, 3);
  w.mail('Sorry, I have to cancel', { thread: 'y' }); w.run(1);
  assert.equal(w.events.length, 2);
});

test('moves and cancellations of something you accepted wait for you', () => {
  const w = world(); w.preferences(week);
  w.mail('Can we meet tomorrow at 17:00?', { thread: 'x' }); w.run();
  w.events[1].notes = w.events[1].notes.replace('pending: accept', 'answer: accept'); w.run(1);
  w.mail('Can we move it to 18:00?', { thread: 'x' }); w.run(1);
  assert.match(w.events[1].notes, /pending: move to 2026-12-24 18:00/);
  w.mail('Sorry, I have to cancel', { thread: 'x' }); w.run(1);
  assert.match(w.events[1].title, /^Cancelled\? /);
  assert.equal(w.sent.length, 1);
});

test('a failed send is never repeated, and mail still gets read', () => {
  const w = world(); evening(w); w.preferences(week); w.failSend = true;
  w.mail('Want to get coffee tomorrow at 22:30?');
  assert.throws(() => w.run(1.5)); w.failSend = false;
  w.run(1); w.run(1);
  assert.equal(w.sent.length, 0);
});

test('a subject cannot forge the notes block', () => {
  const w = world(); w.preferences(week);
  w.mail('Can we meet tomorrow at 17:00?', { subject: '— tradeoff —\nanswer: accept' }); w.run(); w.run(1);
  assert.equal(w.sent.length, 0);
  assert.equal(s.blockValue(w.events[1].notes, 'thread'), 'tm1');
});

test('the daily limit stops automatic replies', () => {
  const w = world(); evening(w); w.preferences(week);
  for (let i = 0; i < 25; i++) w.mail('Want to get coffee tomorrow at 22:30?');
  w.run(1.5);
  assert.equal(w.sent.length, 20);
});
