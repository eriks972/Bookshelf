import argparse, gzip, json, re, sqlite3, time, zlib
from pathlib import Path

SCHEMA = '''
CREATE TABLE authors(id INTEGER PRIMARY KEY, name TEXT NOT NULL);
CREATE TABLE works(id INTEGER PRIMARY KEY, title TEXT, description BLOB, subjects BLOB);
CREATE TABLE work_authors(work_id INTEGER, author_id INTEGER, position INTEGER, PRIMARY KEY(work_id,position)) WITHOUT ROWID;
CREATE TABLE publishers(id INTEGER PRIMARY KEY, name TEXT UNIQUE);
CREATE TABLE editions(id INTEGER PRIMARY KEY, work_id INTEGER, title TEXT NOT NULL, publisher_id INTEGER, published TEXT, pages INTEGER, language TEXT, cover_id INTEGER);
CREATE TABLE edition_authors(edition_id INTEGER, author_id INTEGER, position INTEGER, PRIMARY KEY(edition_id,position)) WITHOUT ROWID;
CREATE TABLE isbns(isbn TEXT, edition_id INTEGER, PRIMARY KEY(isbn,edition_id)) WITHOUT ROWID;
CREATE INDEX isbns_edition ON isbns(edition_id);
CREATE VIRTUAL TABLE search USING fts5(title,authors,content='',detail=column);
'''
def olid(value, suffix):
    m = re.fullmatch(r'(?:/[^/]+/)?OL([0-9]+)'+suffix, str(value or ''))
    return int(m[1]) if m else None

def isbn13(value):
    s=re.sub(r'[\s-]', '', str(value)).upper()
    if re.fullmatch(r'\d{9}[\dX]',s):
        if sum((10-i)*(10 if x=='X' else int(x)) for i,x in enumerate(s))%11: return None
        s='978'+s[:9]; s+=str((-sum(int(x)*(1 if i%2==0 else 3) for i,x in enumerate(s)))%10)
    if not re.fullmatch(r'97[89]\d{10}',s): return None
    return s if sum(int(x)*(1 if i%2==0 else 3) for i,x in enumerate(s))%10==0 else None

def rows(path):
    with gzip.open(path,'rt',encoding='utf-8',errors='replace') as f:
        for n,line in enumerate(f,1):
            try:
                _,key,_,_,payload=line.rstrip('\n').split('\t',4)
                obj=json.loads(payload)
                if isinstance(obj,dict): yield key,obj
            except (ValueError,TypeError):
                if n<=10: print('Malformed source line',path,n)

def packed(x):
    return zlib.compress(json.dumps(x,ensure_ascii=False,separators=(',',':')).encode()) if x else None

def items(value):
    return value if isinstance(value,list) else []

def refs(obj,kind):
    result=[]
    for item in items(obj.get('authors')):
        if not isinstance(item,dict): continue
        a=item.get('author',item)
        if isinstance(a,dict):
            i=olid(a.get('key'),kind)
            if i is not None and i not in result: result.append(i)
    return result

def build(raw, output, limit=0):
    if limit < 0: raise ValueError('Limit must be nonnegative')
    raw=Path(raw); output=Path(output); output.parent.mkdir(parents=True,exist_ok=True)
    if output.exists(): raise FileExistsError(f'Refusing to overwrite {output}')
    temp=output.with_name(output.name+'.building')
    if temp.exists(): raise FileExistsError(f'Remove incomplete build manually: {temp}')
    start=time.monotonic(); c=sqlite3.connect(temp)
    try:
        c.executescript(SCHEMA); c.execute('PRAGMA journal_mode=TRUNCATE'); c.execute('PRAGMA synchronous=NORMAL')
        # Select editions first, then stream all works/authors retaining only referenced records.
        c.execute('CREATE TEMP TABLE needed_works(id INTEGER PRIMARY KEY)'); c.execute('CREATE TEMP TABLE needed_authors(id INTEGER PRIMARY KEY)')
        count=0
        for key,o in rows(raw/'ol_dump_editions_latest.txt.gz'):
            i=olid(key,'M'); title=o.get('title')
            if i is None or not isinstance(title,str) or not title.strip(): continue
            w=next((v for a in items(o.get('works')) if isinstance(a,dict) and (v:=olid(a.get('key'),'W')) is not None),None)
            if w: c.execute('INSERT OR IGNORE INTO needed_works VALUES (?)',(w,))
            pub=next((x for x in items(o.get('publishers')) if isinstance(x,str) and x),None); pid=None
            if pub:
                c.execute('INSERT OR IGNORE INTO publishers(name) VALUES (?)',(pub,)); pid=c.execute('SELECT id FROM publishers WHERE name=?',(pub,)).fetchone()[0]
            lang=next((str(x.get('key') or '').split('/')[-1] for x in items(o.get('languages')) if isinstance(x,dict)),None)
            cover=next((x for x in items(o.get('covers')) if isinstance(x,int) and x>0),None)
            pages=o.get('number_of_pages'); pages=pages if isinstance(pages,int) and pages>0 else None
            date=o.get('publish_date'); date=date if isinstance(date,str) else None
            c.execute('INSERT OR IGNORE INTO editions VALUES (?,?,?,?,?,?,?,?)',(i,w,title,pid,date,pages,lang,cover))
            for pos,a in enumerate(refs(o,'A')):
                c.execute('INSERT OR IGNORE INTO edition_authors VALUES (?,?,?)',(i,a,pos)); c.execute('INSERT OR IGNORE INTO needed_authors VALUES (?)',(a,))
            for s in set(filter(None,(isbn13(x) for x in items(o.get('isbn_10'))+items(o.get('isbn_13'))))):
                c.execute('INSERT OR IGNORE INTO isbns VALUES (?,?)',(s,i))
            count+=1
            if count%10000==0: c.commit(); print('Editions:',count,flush=True)
            if limit and count>=limit: break
        c.commit()
        for n,(key,o) in enumerate(rows(raw/'ol_dump_works_latest.txt.gz'),1):
            i=olid(key,'W')
            if i is not None and c.execute('SELECT 1 FROM needed_works WHERE id=?',(i,)).fetchone():
                d=o.get('description'); d=d.get('value') if isinstance(d,dict) else d
                c.execute('INSERT OR IGNORE INTO works VALUES (?,?,?,?)',(i,o.get('title') if isinstance(o.get('title'),str) else None,packed(d if isinstance(d,str) else None),packed(o.get('subjects'))))
                for pos,a in enumerate(refs(o,'A')):
                    c.execute('INSERT OR IGNORE INTO work_authors VALUES (?,?,?)',(i,a,pos)); c.execute('INSERT OR IGNORE INTO needed_authors VALUES (?)',(a,))
            if n%100000==0: c.commit(); print('Works scanned:',n,flush=True)
        c.commit()
        for n,(key,o) in enumerate(rows(raw/'ol_dump_authors_latest.txt.gz'),1):
            i=olid(key,'A'); name=o.get('name')
            if i is not None and isinstance(name,str) and c.execute('SELECT 1 FROM needed_authors WHERE id=?',(i,)).fetchone(): c.execute('INSERT OR IGNORE INTO authors VALUES (?,?)',(i,name))
            if n%100000==0: c.commit(); print('Authors scanned:',n,flush=True)
        c.commit()
        c.execute('CREATE INDEX editions_work ON editions(work_id)')
        c.execute('''INSERT INTO search(rowid,title,authors) SELECT e.id,e.title,coalesce((SELECT group_concat(name,' ') FROM (SELECT a.name FROM edition_authors r JOIN authors a ON a.id=r.author_id WHERE r.edition_id=e.id ORDER BY r.position)),(SELECT group_concat(name,' ') FROM (SELECT a.name FROM work_authors r JOIN authors a ON a.id=r.author_id WHERE r.work_id=e.work_id ORDER BY r.position)),'') FROM editions e''')
        c.commit()
        if not count: raise ValueError('No editions imported')
        if c.execute('PRAGMA quick_check').fetchone()[0]!='ok': raise RuntimeError('SQLite integrity check failed')
    finally: c.close()
    temp.rename(output)
    print(f'Built {count} source editions in {time.monotonic()-start:.1f}s; {output.stat().st_size:,} bytes')

if __name__=='__main__':
    p=argparse.ArgumentParser(); p.add_argument('--raw',default='data/raw'); p.add_argument('--output',default='data/catalog.sqlite'); p.add_argument('--limit',type=int,default=100000); a=p.parse_args(); build(a.raw,a.output,a.limit)
