import sys, datetime
k=int(sys.argv[1])
starts=[datetime.date(2025,12,6),datetime.date(2026,1,6),datetime.date(2026,2,6),datetime.date(2026,3,6),datetime.date(2026,4,6),datetime.date(2026,5,6),datetime.date(2026,6,6)]
a,b=starts[k],starts[k+1]; days=(b-a).days; n=round(26000*days/182)
sql=open('supabase/seed_history_chunk_template.sql').read()
print(sql.replace('{D_FROM}',str(a)).replace('{DAYS}',str(days)).replace('{N}',str(n)).replace('{K}',str(k+1)).replace('{SEED}',str(0.1+k/10)))
