# Turns the EPA fuel economy file (fueleconomy.gov/feg/epadata/vehicles.csv, U.S. government, free to use) into small tab-separated files for vehicle_configs.
# python3 -I build.py vehicles.csv <output folder>     Nothing is guessed: a field the EPA left blank stays blank.
import csv, sys, os, collections
D={'4-Wheel Drive':'4WD','Part-time 4-Wheel Drive':'4WD','4-Wheel or All-Wheel Drive':'4WD or AWD','All-Wheel Drive':'AWD','Front-Wheel Drive':'FWD','Rear-Wheel Drive':'RWD','2-Wheel Drive':'2WD','':''}
out={}; skip=0
for r in csv.DictReader(open(sys.argv[1],encoding='utf-8')):
    g=lambda k:(lambda v:'' if v=='NA' else v)((r.get(k) or '').replace('\t',' ').strip()); atv,f1,f2=g('atvType'),g('fuelType1'),g('fuelType2'); ev=f1=='Electricity' and not f2; plug='Plug-in' in atv; hyb=atv=='Hybrid' or 'Hybrid' in atv
    fuel={'Regular Gasoline':'Gasoline','Premium Gasoline':'Gasoline','Midgrade Gasoline':'Gasoline','Electricity':'Electric'}.get(f1,f1)
    if hyb: fuel+=' / Electric'
    elif f2 and not ev: fuel+=' / '+{'Electricity':'Electric'}.get(f2,f2)
    l=g('displ'); l='%.1f'%float(l) if l and float(l)>0 else ''; c=g('cylinders'); c=str(int(float(c))) if c and float(c)>0 else ''; turbo=g('tCharger')=='T'; sup=g('sCharger')=='S'
    eng='Battery Electric' if ev else 'Hydrogen Fuel Cell' if f1=='Hydrogen' else ' '.join(x for x in [l+'L' if l else '','Turbo' if turbo else 'Supercharged' if sup else '',c+'-Cylinder' if c else '','Diesel' if f1=='Diesel' else '','Plug-in Hybrid' if plug else 'Hybrid' if hyb else ''] if x)
    if not g('make') or not g('model') or not eng or g('drive') not in D: skip+=1; continue
    t='CVT' if g('trany') in ('Automatic (variable gear ratios)','Automatic (AV)') else g('trany'); asp='Turbocharged and supercharged' if turbo and sup else 'Turbocharged' if turbo else 'Supercharged' if sup else ''
    k=(g('year'),g('make'),g('model'),g('baseModel'),eng,l if not ev else '',c,fuel,asp,t,D[g('drive')],g('VClass')); out.setdefault(k,g('id'))
rows=sorted((k+(i,) for k,i in out.items()),key=lambda x:(int(x[0]),x[1],x[2],int(x[-1]))); n=9000
for i in range(0,len(rows),n): open(os.path.join(sys.argv[2],'epa-%d.tsv'%(i//n+1)),'w',encoding='utf-8').write('\n'.join('\t'.join(x) for x in rows[i:i+n])+'\n')
print(len(rows),'rows,',skip,'skipped',rows[0][0],'-',rows[-1][0]); print(collections.Counter(x[4].split()[-1] for x in rows).most_common(8))
