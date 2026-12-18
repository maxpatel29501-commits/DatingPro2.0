"""Offline DatingPro2.0 session utilities. No device or AI calls.

CLI: python scripts/session_support.py {evaluate,select,judge,init,append,report} INPUT.json
JSON is UTF-8. Device outcomes must come from the DatingPro2.0 MCP.
"""
import csv
import json
import os
import re
import sys
import zipfile
from decimal import Decimal, ROUND_HALF_UP
from difflib import SequenceMatcher
from pathlib import Path
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parent.parent
WEIGHTS = dict(zip('ABCDE', (25, 25, 20, 15, 15)))
SELECT_WEIGHTS = (30, 25, 20, 15, 10)
JUDGE_WEIGHTS = (25, 25, 20, 20, 10)
CONFIRM = {'Priority Like': 'SEND TAP COMPLETED; PROFILE ADVANCEMENT VERIFIED.',
           'Skip': 'SKIP CONFIRMED - PROFILE ADVANCED'}


def number(value, maximum=10):
    if isinstance(value, bool) or not isinstance(value, (int, float, Decimal)):
        raise ValueError('Expected numeric score')
    n = Decimal(str(value))
    if not n.is_finite() or not 0 <= n <= maximum:
        raise ValueError('Score out of range')
    return n


def weighted(scores, weights):
    if len(scores) != len(weights):
        raise ValueError('Wrong number of dimensions')
    return sum(number(s)*w for s, w in zip(scores, weights))/100


def evaluate(data):
    if data.get('hard_gate'):
        return dict(action='Skip', score='Not evaluated', raw_score=None)
    cats = data['categories']
    if set(cats) != set(WEIGHTS):
        raise ValueError('All five categories required')
    usable = {}
    for k, v in cats.items():
        if v is None:
            continue
        score = number(v['score'], 100)
        q = v['quality']
        if score not in (0, 25, 50, 75, 100) or type(q) is not int or q not in (1, 2, 3):
            raise ValueError('Invalid anchor or evidence quality')
        if (score == 75 and q < 2) or (score == 100 and q < 3):
            raise ValueError('Insufficient evidence quality for anchor')
        usable[k] = (score, q)
    coverage = sum(WEIGHTS[k] for k in usable)
    strong = sum(q >= 2 for _, q in usable.values())
    contradiction = data.get('contradiction', False)
    confidence = ('High' if len(usable) >= 4 and strong >= 3 and ('B' in usable or 'C' in usable)
                  else 'Medium' if len(usable) >= 3 and strong >= 2 else 'Low')
    if contradiction:
        confidence = 'Low'
    if contradiction or len(usable) < 3 or coverage < 60:
        return dict(action='Skip', score='Insufficient information', raw_score=None,
                    coverage=coverage, confidence=confidence)
    raw = sum(score*WEIGHTS[k] for k, (score, _) in usable.items())/coverage
    return dict(action='Priority Like' if raw > 50 and confidence != 'Low' and not data.get('incomplete') else 'Skip',
                score=str(raw.quantize(Decimal('.1'), rounding=ROUND_HALF_UP)), raw_score=str(raw),
                coverage=coverage, confidence=confidence)


def records(items, rows):
    if len(items) != len(rows) or not items:
        raise ValueError('Missing or extra evaluation records')
    indexed = {}
    for row in rows:
        i = row['index']
        if type(i) is not int or not 0 <= i < len(items) or i in indexed:
            raise ValueError('Invalid or duplicate record index')
        indexed[i] = row
    return indexed


def select(data):
    pairs = data['pairs']
    for pair in pairs:
        if not all(isinstance(pair.get(k), str) and pair[k].strip() for k in ('prompt', 'answer')):
            raise ValueError('Empty or invalid prompt pair')
    ranked = []
    for i, row in records(pairs, data['records']).items():
        if not isinstance(row['rationale'], str) or not row['rationale'].strip():
            raise ValueError('Missing rationale')
        s = row['scores']
        ranked.append((weighted(s, SELECT_WEIGHTS), number(s[2]), number(s[1]), -i))
    best = max(ranked)
    return {'selected_index': -best[3] if best[0] >= Decimal('3.5') else None,
            'selection_scores': {str(-x[3]): str(x[0]) for x in ranked}}


def valid_comment(s):
    return isinstance(s, str) and bool(re.fullmatch(r"[A-Za-z0-9 ,.!'?:-]{1,200}", s)) and s == s.strip() and '  ' not in s


def normalized(s):
    return ' '.join(re.findall(r'[a-z0-9]+', s.lower()))


def judge(data):
    candidates = data['candidates']
    if not 1 <= len(candidates) <= 3 or not 1 <= data['attempt'] <= 5:
        raise ValueError('Candidate or attempt limit')
    if data['pair'] != data['source_pair']:
        raise ValueError('Prompt-answer binding mismatch')
    rows = records(candidates, data['records'])
    output, passing = [], []
    prior = list(data.get('previous_rejected', []))
    for i, candidate in enumerate(candidates):
        row = rows[i]
        if not isinstance(candidate, str):
            raise ValueError('Invalid candidate')
        if type(row['hard_reject']) is not bool or type(row['pass']) is not bool:
            raise ValueError('Invalid judge flags')
        reasons = row['reasons']
        if not isinstance(reasons, list) or any(not isinstance(x, str) or not x.strip() for x in reasons):
            raise ValueError('Invalid rejection reasons')
        if not isinstance(row['explanation'], str) or not row['explanation'].strip():
            raise ValueError('Missing explanation')
        number(row['reported_q'])
        s = row['scores']; q = weighted(s, JUDGE_WEIGHTS)
        reasons = list(reasons)
        n = normalized(candidate)
        if not valid_comment(candidate): reasons.append('Invalid execution text')
        if n == normalized(data['pair']['answer']): reasons.append('Answer restatement')
        if n in ('love that', 'that sounds amazing', 'tell me more', 'haha that is funny', 'same here'):
            reasons.append('Generic filler')
        if any(n == normalized(x) or SequenceMatcher(None, n, normalized(x)).ratio() >= .92 for x in prior):
            reasons.append('Duplicate or near-duplicate')
        if row['hard_reject']: reasons.append('Contextual hard rejection')
        if q < Decimal('7.5') or number(s[0]) < Decimal('7.5') or number(s[1]) < Decimal('7.5'):
            reasons.append('Quality threshold')
        if not reasons: passing.append((q, number(s[0]), number(s[1]), -i))
        output.append(dict(index=i, q=str(q), accepted=not reasons, reasons=reasons))
        prior.append(candidate)
    return dict(selected_index=-max(passing)[3] if passing else None, records=output)


W = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'
ET.register_namespace('w', W)


def docx(path, entries):
    # Minimal native Word OOXML, dependency-free; all text is escaped by ElementTree.
    def el(parent, tag, **attrs):
        return ET.SubElement(parent, '{'+W+'}'+tag, {'{'+W+'}'+k: str(v) for k,v in attrs.items()})
    root = ET.Element('{'+W+'}document'); body = el(root, 'body')
    def para(text, bold=False, keep=False):
        p = el(body, 'p'); props = el(p,'pPr'); el(props,'spacing',after=100,line=264,lineRule='auto')
        if keep: el(props,'keepNext')
        r = el(p,'r'); rp = el(r,'rPr'); el(rp,'rFonts',ascii='Times New Roman',hAnsi='Times New Roman'); el(rp,'sz',val=24)
        if bold: el(rp,'b')
        t = el(r,'t'); t.text = text
    for i, entry in enumerate(entries,1):
        para(f"Profile {i} — {entry['name']}", True, True)
        score = entry['score']; para(f"Score: {score}" + ('/100' if score not in ('Not evaluated','Insufficient information') else ''), keep=True)
        para('Action: '+entry['action'], keep=True)
        if entry['action'] == 'Priority Like':
            for label,key in [('Prompt answered','prompt'),('Exact answer','answer'),('Comment sent','comment')]:
                para(label+': '+entry[key],keep=True)
        para('----------------------------------------')
    para('RUNNING TOTALS', True, True)
    para(f'Profiles evaluated: {len(entries)}',keep=True)
    para(f"Priority Likes confirmed: {sum(e['action']=='Priority Like' for e in entries)}",keep=True)
    para(f"Skips confirmed: {sum(e['action']=='Skip' for e in entries)}")
    sec = el(body,'sectPr'); el(sec,'pgSz',w=12240,h=15840); el(sec,'pgMar',top=1440,bottom=1440,left=1440,right=1440)
    tmp = path.with_suffix('.tmp')
    with zipfile.ZipFile(tmp,'w',zipfile.ZIP_DEFLATED) as z:
        z.writestr('[Content_Types].xml','<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>')
        z.writestr('_rels/.rels','<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>')
        z.writestr('word/document.xml',ET.tostring(root,encoding='utf-8',xml_declaration=True))
    os.replace(tmp,path)


def session(data, command):
    if command not in ('init', 'append', 'report'):
        raise ValueError('Unknown session command')
    sid = data['session_id']
    if not re.fullmatch(r'\d{4}-\d{2}-\d{2}_\d{2}-\d{2}', sid): raise ValueError('Invalid session id')
    folder = ROOT/'session-reports'; folder.mkdir(exist_ok=True)
    state = folder/f'DatingPro2_Session_{sid}.json'
    report = state.with_suffix('.docx')
    if command == 'init':
        with state.open('x',encoding='utf-8') as f: json.dump([],f)
    entries = json.loads(state.read_text(encoding='utf-8'))
    if command == 'append':
        e = data['entry']; action = e['action']
        if action not in CONFIRM or not e['tool_result'].strip().endswith(CONFIRM[action]): raise ValueError('Unconfirmed action')
        if not isinstance(e['name'],str) or not e['name'].strip(): raise ValueError('Invalid name')
        if e['score'] not in ('Not evaluated','Insufficient information'):
            score = Decimal(str(e['score']))
            if not score.is_finite() or not 0 <= score <= 100: raise ValueError('Invalid display score')
            e['score'] = str(score)
        if action == 'Priority Like' and (not valid_comment(e['comment']) or not e['prompt'] or not e['answer'] or e['score'] in ('Not evaluated','Insufficient information')): raise ValueError('Invalid confirmed Like')
        if e['event_id'] in {x['event_id'] for x in entries}: raise ValueError('Duplicate event')
        if not isinstance(e['reason'], str) or not e['reason'].strip(): raise ValueError('Missing evaluation reason')
        if not isinstance(e.get('evaluation'), dict): raise ValueError('Missing internal evaluation record')
        entries.append(e)
        tmp = state.with_suffix('.tmp'); tmp.write_text(json.dumps(entries,ensure_ascii=False,indent=2),encoding='utf-8'); os.replace(tmp,state)
    docx(report, entries)
    if command == 'append':
        log = ROOT/'hinge-log.csv'
        exists = log.exists() and log.stat().st_size > 0
        with log.open('a',encoding='utf-8' if exists else 'utf-8-sig',newline='') as f:
            fields = ['date','first_name','age','height','decision','reason','comment']
            writer = csv.DictWriter(f,fieldnames=fields,quoting=csv.QUOTE_ALL)
            if not exists: writer.writeheader()
            writer.writerow(dict(date=sid[:10],first_name=e['name'],age=e.get('age') if e.get('age') is not None else 'unknown',
                                 height=e.get('height') or 'unknown',decision='LIKE - CONFIRMED' if action=='Priority Like' else 'SKIP - CONFIRMED',
                                 reason=e['reason'],comment=e['comment'] if action=='Priority Like' else ''))
        if action == 'Priority Like':
            with (ROOT/'liked-profiles.md').open('a',encoding='utf-8') as f:
                f.write(f"\n\n### {sid} — Profile {len(entries)} — {e['name']}\n\n- **Action:** Priority Like (automatic; confirmed advancement)\n- **Prompt answered:** {e['prompt']}\n- **Exact answer:** {e['answer']}\n- **Comment sent:** {e['comment']}\n\n---\n")
    return {'report':str(report), 'evaluated':len(entries), 'likes':sum(e['action']=='Priority Like' for e in entries), 'skips':sum(e['action']=='Skip' for e in entries)}


if __name__ == '__main__':
    command, filename = sys.argv[1:]
    data = json.loads(Path(filename).read_text(encoding='utf-8-sig'))
    result = {'evaluate':evaluate,'select':select,'judge':judge}[command](data) if command in ('evaluate','select','judge') else session(data,command)
    print(json.dumps(result,ensure_ascii=True))
