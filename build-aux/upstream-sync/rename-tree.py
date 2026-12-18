#!/usr/bin/env python3
# Copyright 2026 Gale contributors
# SPDX-License-Identifier: LGPL-2.1-or-later
"""Renames Geary to Gale in a commit's tree and prints the new tree's id.

  rename-tree.py COMMIT

File names and the contents of text files are renamed. References to
the Geary project itself ("GNOME/geary", "Geary contributors") are
kept. Needs no checkout; used by merge-upstream.sh.
"""
import subprocess,sys,re,os,tempfile
def git(*a,inp=None,env=None): return subprocess.run(['git',*a],input=inp,stdout=subprocess.PIPE,check=True,env=env).stdout
KEEP=re.compile(rb'(GNOME/geary|Geary [Cc]ontributors)')
def T(s):
    return b''.join(p if i%2 else T1(p) for i,p in enumerate(KEEP.split(s)))
def T1(s):
    s=s.replace(b'/org/gnome/Geary',b'/io/github/dragosboca/Gale').replace(b'org.gnome.Geary',b'io.github.dragosboca.Gale').replace(b'org/gnome/Geary',b'io/github/dragosboca/Gale').replace(b'org_gnome_Geary',b'io_github_dragosboca_Gale').replace(b'org_gnome_geary',b'io_github_dragosboca_gale')
    return s.replace(b'Geary',b'Gale').replace(b'geary',b'gale').replace(b'GEARY',b'GALE')
src=sys.argv[1]
ents=[e.split(b'\t',1) for e in git('ls-tree','-rz',src).split(b'\0') if e]
ids=[m.split()[2] for m,_ in ents if m.split()[1]==b'blob']
p=subprocess.run(['git','cat-file','--batch'],input=b'\n'.join(ids)+b'\n',stdout=subprocess.PIPE,check=True).stdout
blobs={};i=0
for x in ids:
    j=p.index(b'\n',i); n=int(p[i:j].split()[2]); blobs[x]=p[j+1:j+1+n]; i=j+1+n+1
new={}
out=[]
for m,path in ents:
    mode,typ,oid=m.split()
    if typ==b'blob' and mode!=b'120000':
        d=blobs[oid]
        if b'\0' not in d:
            t=T(d)
            if t!=d:
                if oid not in new: new[oid]=git('hash-object','-w','--stdin',inp=t).strip()
                oid=new[oid]
    out.append(mode+b' '+typ+b' '+oid+b'\t'+T(path))
env=dict(os.environ,GIT_INDEX_FILE=tempfile.mktemp())
git('update-index','-z','--index-info',inp=b'\0'.join(out)+b'\0',env=env)
print(git('write-tree',env=env).decode().strip()); os.unlink(env['GIT_INDEX_FILE'])
