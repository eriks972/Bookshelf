import gzip,json
from fastapi.testclient import TestClient
from catalog.build import build,isbn13
from catalog.api import app

def test_catalog(tmp_path,monkeypatch):
    data={'editions':[('/books/OL1M',{'title':'The Hobbit','works':[{'key':'/works/OL2W'}],'isbn_13':['9780547928227'],'isbn_10':['054792822X'],'covers':[123]})], 'works':[('/works/OL2W',{'title':'The Hobbit','description':{'value':'Sample description'},'subjects':['Fantasy'],'authors':[{'author':{'key':'/authors/OL3A'}}]})], 'authors':[('/authors/OL3A',{'name':'J. R. R. Tolkien'})]}
    for kind,records in data.items():
        with gzip.open(tmp_path/f'ol_dump_{kind}_latest.txt.gz','wt') as f:
            for k,o in records: f.write('\t'.join(['type',k,'1','date',json.dumps(o)])+'\n')
    out=tmp_path/'catalog.sqlite'; build(tmp_path,out,1); monkeypatch.setenv('CATALOG_DB',str(out)); client=TestClient(app)
    assert client.get('/health').status_code==200
    assert client.get('/v1/books/isbn/054792822X').json()['items'][0]['authors']==['J. R. R. Tolkien']
    assert client.get('/v1/books/search',params={'q':'Tolkien Hobbit'}).json()['items'][0]['id']=='OL1M'
    assert client.get('/v1/editions/OL1M').json()['description']=='Sample description'
    assert client.get('/v1/books/isbn/123').status_code==400
    assert client.get('/v1/books/search',params={'q':'nonexistent'}).json()=={'items':[]}
    assert client.get('/v1/editions/OL999M').status_code==404
    assert isbn13('054792822X')=='9780547928227'
