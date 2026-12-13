import os, re, sqlite3, json, zlib
from pathlib import Path
from contextlib import contextmanager
from fastapi import FastAPI, HTTPException, Query
from .build import isbn13, olid
app=FastAPI(title='Bookcase Catalog',version='0.1.0')
@contextmanager
def db():
    path=Path(os.getenv('CATALOG_DB','data/catalog.sqlite')).resolve()
    if not path.is_file(): raise HTTPException(503,'Catalog not built')
    c=sqlite3.connect(path.as_uri()+'?mode=ro',uri=True); c.row_factory=sqlite3.Row
    try: yield c
    finally: c.close()
def unpack(v): return json.loads(zlib.decompress(v)) if v else None
def book(c,i):
    r=c.execute('SELECT e.*,p.name publisher,w.description,w.subjects FROM editions e LEFT JOIN publishers p ON p.id=e.publisher_id LEFT JOIN works w ON w.id=e.work_id WHERE e.id=?',(i,)).fetchone()
    if not r: raise HTTPException(404,'Edition not found')
    authors=[x[0] for x in c.execute('SELECT a.name FROM edition_authors r JOIN authors a ON a.id=r.author_id WHERE r.edition_id=? ORDER BY r.position',(i,))]
    if not authors: authors=[x[0] for x in c.execute('SELECT a.name FROM work_authors r JOIN authors a ON a.id=r.author_id WHERE r.work_id=? ORDER BY r.position',(r['work_id'],))]
    return dict(id=f'OL{i}M',work_id=f"OL{r['work_id']}W" if r['work_id'] else None,title=r['title'],authors=authors,isbn_13=[x[0] for x in c.execute('SELECT isbn FROM isbns WHERE edition_id=? ORDER BY isbn',(i,))],publisher=r['publisher'],publication_date=r['published'],page_count=r['pages'],language=r['language'],cover_id=r['cover_id'],description=unpack(r['description']),subjects=unpack(r['subjects']) or [],source='openlibrary_dump')
@app.get('/health')
def health():
    with db() as c: c.execute('SELECT id FROM editions LIMIT 1').fetchone()
    return {'status':'ok'}
@app.get('/v1/books/isbn/{isbn}')
def by_isbn(isbn:str):
    s=isbn13(isbn)
    if not s: raise HTTPException(400,'Invalid ISBN')
    with db() as c:
        ids=c.execute('SELECT edition_id FROM isbns WHERE isbn=? ORDER BY edition_id LIMIT 50',(s,)).fetchall()
        if not ids: raise HTTPException(404,'ISBN not found')
        return {'items':[book(c,x[0]) for x in ids]}
@app.get('/v1/editions/{edition_id}')
def edition(edition_id:str):
    i=olid(edition_id,'M')
    if i is None: raise HTTPException(400,'Invalid edition ID')
    with db() as c: return book(c,i)
@app.get('/v1/books/search')
def search(q:str=Query(min_length=1,max_length=200),limit:int=Query(20,ge=1,le=50)):
    tokens=re.findall(r'[^\W_]+',q,flags=re.UNICODE)[:12]
    if not tokens: return {'items':[]}
    match=' AND '.join('"'+t+'"*' for t in tokens)
    with db() as c:
        ids=c.execute('SELECT rowid FROM search WHERE search MATCH ? ORDER BY rank LIMIT ?',(match,limit)).fetchall()
        return {'items':[book(c,x[0]) for x in ids]}
