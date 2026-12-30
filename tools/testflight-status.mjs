// Is TestFlight open to hop again? Reads App Store Connect (nothing changes):
// the newest builds, the testers' states and the Internal group. Since the
// individual membership on team 5AD7QB9795 lapsed (2026-12-15) every call
// answers 403 FORBIDDEN.REQUIRED_AGREEMENTS_MISSING_OR_EXPIRED; once that is
// renewed and its agreements accepted, they answer 200 again.
//   node tools/testflight-status.mjs                 exit 0 open, 2 blocked, 1 other error
//   node tools/testflight-status.mjs --invite <email>  also re-sends that tester's invitation
// The invitation is an email from Apple to that person: send it only when asked.
import crypto from 'crypto'; import fs from 'fs'; import os from 'os';
// Temporarily the roomxlab team (see TF_TEAM in the Makefile).
const KEY_ID = process.env.ASC_KEY_ID || 'D385ZQSZ6W';
const ISSUER = process.env.ISSUER || '750e1cbe-d529-4bd2-a07d-abe9b20fb07d';
const BUNDLE = process.env.TF_BUNDLE || 'com.roomxlab.hop';
const TESTERS = ['euruswind@gmail.com', 'kchen2013@gmail.com'];
const at = process.argv.indexOf('--invite');
const inviteEmail = at > 0 ? process.argv[at + 1] : null;
if (at > 0 && !inviteEmail) { console.error('usage: testflight-status.mjs [--invite <email>]'); process.exit(1); }
const key = fs.readFileSync(`${os.homedir()}/.appstoreconnect/private_keys/AuthKey_${KEY_ID}.p8`, 'utf8');
const jwt = () => {
  const b = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const h = b({ alg: 'ES256', kid: KEY_ID, typ: 'JWT' }), p = b({ iss: ISSUER, iat: now, exp: now + 600, aud: 'appstoreconnect-v1' });
  return `${h}.${p}.${crypto.sign('sha256', Buffer.from(`${h}.${p}`), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url')}`;
};
const api = async (path, method = 'GET', body) => {
  const r = await fetch('https://api.appstoreconnect.apple.com' + path, { method, headers: { Authorization: 'Bearer ' + jwt(), 'Content-Type': 'application/json' }, body: body && JSON.stringify(body) });
  return { status: r.status, json: r.status === 204 ? null : await r.json().catch(() => null) };
};
// The app record for BUNDLE, and its own internal tester group.
const appRes = await api(`/v1/apps?filter[bundleId]=${BUNDLE}&fields[apps]=bundleId`);
const APP = appRes.json?.data?.find((a) => a.attributes.bundleId === BUNDLE)?.id;
if (!APP) {
  console.error(`no App Store Connect app for ${BUNDLE} (status ${appRes.status}${appRes.json?.errors ? ' ' + appRes.json.errors[0].code : ''})`);
  process.exit(2);
}
const groups = await api(`/v1/apps/${APP}/betaGroups?fields[betaGroups]=name,isInternalGroup`);
const GROUP = groups.json?.data?.find((g) => g.attributes.isInternalGroup)?.id;
const why = (r) => r.json?.errors?.[0]?.code || r.json?.errors?.[0]?.detail || '';

const builds = await api(`/v1/builds?filter[app]=${APP}&sort=-uploadedDate&limit=3&fields[builds]=version,processingState,uploadedDate,expired`);
if (builds.status === 403) {
  console.log(`BLOCKED: ${why(builds)}`);
  console.log('Renew the membership of team 5AD7QB9795, then accept the agreements App Store Connect shows.');
  process.exit(2);
}
if (builds.status !== 200) { console.error(`builds: ${builds.status} ${why(builds)}`); process.exit(1); }
console.log('OPEN: App Store Connect answers for hop again.');
for (const b of builds.json.data) {
  const a = b.attributes;
  console.log(`  build ${a.version}  ${a.processingState}${a.expired ? ' (expired)' : ''}  uploaded ${a.uploadedDate?.slice(0, 10)}`);
}
const group = await api(`/v1/betaGroups/${GROUP}?fields[betaGroups]=name,isInternalGroup`);
console.log(`  group ${group.json?.data?.attributes?.name || '?'}: ${group.status}`);
const found = {};
for (const email of TESTERS) {
  const t = await api(`/v1/betaTesters?filter[email]=${encodeURIComponent(email)}&fields[betaTesters]=email,state,inviteType`);
  const x = t.json?.data?.[0];
  found[email] = x;
  console.log(`  tester ${email}: ${x ? x.attributes.state : `not listed (${t.status} ${why(t)})`}`);
}
if (inviteEmail) {
  const x = found[inviteEmail] || (await api(`/v1/betaTesters?filter[email]=${encodeURIComponent(inviteEmail)}`)).json?.data?.[0];
  if (!x) { console.error(`no tester ${inviteEmail} on hop: add them to the Internal group first`); process.exit(1); }
  const inv = await api('/v1/betaTesterInvitations', 'POST', { data: { type: 'betaTesterInvitations',
    relationships: { app: { data: { type: 'apps', id: APP } }, betaTester: { data: { type: 'betaTesters', id: x.id } } } } });
  console.log(`  invitation to ${inviteEmail}: ${inv.status === 201 ? 'sent' : `${inv.status} ${why(inv)}`}`);
  if (inv.status !== 201) process.exit(1);
}
