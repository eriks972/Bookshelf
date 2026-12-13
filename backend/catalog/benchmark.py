import argparse, sqlite3, time
from pathlib import Path
p=argparse.ArgumentParser(); p.add_argument('database'); a=p.parse_args(); path=Path(a.database); c=sqlite3.connect(path.resolve().as_uri()+'?mode=ro',uri=True)
n=c.execute('SELECT count(*) FROM editions').fetchone()[0]; print('Editions:',n,'bytes:',path.stat().st_size,'bytes/edition (including related data):',round(path.stat().st_size/max(n,1),1))
try:
 for name,size in c.execute('SELECT name,sum(pgsize) FROM dbstat GROUP BY name ORDER BY 2 DESC'): print(name,size)
except sqlite3.OperationalError: print('dbstat unavailable')
for label,sql,params in [('ISBN','SELECT edition_id FROM isbns WHERE isbn=?',c.execute('SELECT isbn FROM isbns LIMIT 1').fetchone()),('Search','SELECT rowid FROM search WHERE search MATCH ? ORDER BY rank LIMIT 20',('"hobbit"*',))]:
 if params:
  t=time.perf_counter(); result=c.execute(sql,params).fetchall(); print(label,len(result),'rows',round((time.perf_counter()-t)*1000,2),'ms (single query)')
