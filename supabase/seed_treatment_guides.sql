-- Treatment guide starter entries (6 Dec 2026). ALL ARE DRAFTS: the owner reads, edits and approves each one
-- in Sales → Assets & Branch Info → Treatment guide before MIRA may use it.
-- Written in the cautious, consultation-first style of studio25salons.com (e.g. the Hair Smoothing page);
-- durations match the service list. No prices, no brand claims, no medical claims.
do $$
declare v_org uuid := '00000000-0000-0000-0000-000000000025'; v_src text := 'Starter draft (Claude, 6 Dec 2026) — review before approving';
begin
  insert into public.treatment_guides (org_id, topic, aliases, service_category, related_services, what_it_is, good_for, not_for, session, lasts, aftercare, compare, status, source)
  select v_org, x.topic, x.aliases, x.cat, x.rel, x.what, x.good, x.notfor, x.session, x.lasts, x.after, x.cmp, 'draft', v_src
  from (values
  ('Protein treatment', array['protein','protein spa','protein hair treatment','hair protein','baal kamzor','damaged hair','hair fall treatment'], 'TREAT',
   array['Hair spa','Bond-repair treatment','Argan oil ritual'],
   'A conditioning treatment that adds proteins to the hair to strengthen weak, damaged or over-processed strands, so hair feels stronger and less prone to breakage.',
   'Hair that is weak, breaking, stretchy when wet, or damaged by colour, smoothening or heat styling.',
   'Too much protein can make hair feel stiff or dry, so the stylist checks your hair first. Hair fall from the roots can have medical causes; for that, see a doctor or dermatologist.',
   'Usually about an hour, as part of a hair spa or bond-repair service.', 'Results build up over a few sessions; how long they last depends on your hair and routine.',
   'Use a gentle shampoo and conditioner, reduce hot styling, and use a heat protectant.',
   'Protein strengthens; a moisture or argan oil treatment softens. Bond repair works inside the hair on chemically damaged strands. The stylist suggests the right one after checking your hair.'),

  ('Keratin treatment', array['keratin','keratin smoothing','kerastraight','frizz treatment','frizz free'], 'TREAT',
   array['Keratin treatment','Hair smoothening'],
   'A semi-permanent treatment that coats the hair with keratin and seals it with heat, to reduce frizz and make hair smoother, shinier and easier to manage. Hair keeps some natural movement.',
   'Frizzy, unruly or humid-sensitive hair, and anyone who wants easier everyday styling.',
   'Not usually done during pregnancy or on a sensitive or broken scalp; tell the stylist about allergies and any recent colour or chemical treatment. Some formulas have strong fumes.',
   'About 3 hours.', 'Usually a few months, depending on hair type, washing routine and aftercare.',
   'Follow the stylist''s instructions on when you can first wash and tie your hair. Use sulphate-free shampoo, avoid swimming in chlorine soon after, and use a heat protectant.',
   'Keratin and smoothening both reduce frizz; formulas and results differ, and neither makes hair poker-straight like rebonding. The stylist explains which suits your hair.'),

  ('Hair smoothening', array['smoothening','smoothing','smoothning','smooth hair','straight hair','frizz'], 'TREAT',
   array['Hair smoothening','Keratin treatment'],
   'A professional treatment that reduces frizz and makes hair softer, smoother and easier to manage, while keeping some natural movement. It is not the same as permanent straightening.',
   'Frizzy, dry-looking or rough hair, and hair that is hard to manage in humid weather.',
   'The stylist checks your hair''s condition and any previous chemical treatments first. Tell us about pregnancy, allergies or scalp problems.',
   'About 3 hours.', 'Varies with hair type, growth, washing, humidity and aftercare; the stylist suggests when to maintain it.',
   'Use products for treated hair, avoid too much heat, use a heat protectant, keep hair conditioned, and avoid other chemical treatments straight after.',
   'Smoothening reduces frizz with a natural finish. Rebonding (permanent straightening) changes the hair structure for a very straight look. Keratin is a similar frizz treatment with a different formula.'),

  ('Hair botox', array['botox','hair botox','botox treatment','deep conditioning'], 'TREAT',
   array['Hair botox'],
   'A deep-conditioning hair treatment (not an injection and not medical botox) that fills and coats the hair to make it look fuller, shinier and smoother, and reduce frizz.',
   'Dry, dull, frizzy or damaged hair that needs softness and shine.',
   'Tell the stylist about recent colour or smoothening, allergies, pregnancy or scalp problems.',
   'About 3 hours.', 'Usually a few weeks to a few months, depending on hair and aftercare.',
   'Use sulphate-free shampoo, condition regularly and limit hot styling.',
   'Hair botox is mainly about conditioning and shine; keratin and smoothening focus more on reducing frizz.'),

  ('Bond-repair treatment', array['bond repair','bond builder','damaged hair repair','after colour damage','bleach damage'], 'TREAT',
   array['Bond-repair treatment'],
   'A treatment that helps repair the internal bonds of hair damaged by bleaching, colouring, smoothening or heat, so hair feels stronger and breaks less.',
   'Bleached, highlighted, heavily coloured or chemically treated hair, or hair that breaks easily.',
   'The stylist checks how damaged the hair is; very damaged hair may need a few sessions and a trim.',
   'About an hour.', 'Builds up over sessions; it can also be added to colour services.',
   'Gentle shampoo, regular conditioning, less heat, and a trim when the stylist suggests.',
   'Bond repair works inside the hair on chemical damage; protein and hair spa treatments strengthen and condition from the outside.'),

  ('Hair spa', array['hair spa','spa','hair massage','oil treatment','dry hair'], 'TREAT',
   array['Hair spa','Argan oil ritual','Head massage'],
   'A relaxing treatment with cleansing, a nourishing mask, steam and a head massage, to condition the hair and scalp and leave hair soft and shiny.',
   'Dry, dull or tired hair, and anyone who wants a relaxing scalp and hair treatment.',
   'Tell the stylist if you have a sensitive scalp, cuts or a scalp condition.',
   'About an hour.', 'Best as a regular routine, for example monthly, as the stylist suggests.',
   'Avoid hot styling for a day or two and use a gentle shampoo.',
   'Hair spa conditions and relaxes; protein or bond-repair treatments target weak or damaged hair.'),

  ('Anti-dandruff and scalp treatment', array['dandruff','rusi','scalp','itchy scalp','flaky scalp','oily scalp','scalp treatment'], 'TREAT',
   array['Anti-dandruff treatment','Scalp treatment'],
   'A salon treatment that deep-cleans the scalp, removes flakes and build-up, and soothes it, to help with mild dandruff and an oily or itchy scalp.',
   'Mild dandruff, flaky or oily scalp, and product build-up.',
   'Severe, painful, bleeding or long-lasting scalp problems, patches of hair loss, or infections need a dermatologist, not a salon treatment.',
   'About an hour.', 'Usually needs a few sessions plus the right shampoo at home.',
   'Use the recommended shampoo, wash pillow covers often, and avoid heavy oils if your scalp is oily.',
   null),

  ('Global hair colour', array['hair colour','global colour','full colour','grey coverage','safed baal','root touch up','ammonia free'], 'COLOUR',
   array['Global hair colour','Root touch-up','Hair gloss'],
   'Colouring all the hair in one shade, for grey coverage or a new look, from natural browns to bold reds and coppers. Root touch-up colours only the new growth.',
   'Covering greys, changing your shade, or adding richness and shine.',
   'A patch test is advised before colour, especially first-time or after a gap, because colour can cause allergic reactions. Tell us about pregnancy, scalp problems or recent henna.',
   'About 2 hours for global colour, about 1 hour for a root touch-up.', 'Roots usually need a touch-up every few weeks as hair grows.',
   'Use colour-safe, sulphate-free shampoo, wash with lukewarm water, and protect hair from sun and chlorine.',
   'Global colour is one shade all over; highlights and balayage add lighter strands for dimension. Hair gloss adds shine and tone with a lighter touch.'),

  ('Highlights, balayage and ombre', array['highlights','balayage','ombre','streaks','fashion colour','blonde','sun kissed'], 'COLOUR',
   array['Highlights','Balayage','Ombre','Fashion colour streaks'],
   'Ways to add lighter or coloured strands. Highlights are placed in sections from the root; balayage is hand-painted for a soft, natural, sun-kissed look; ombre goes from darker roots to lighter ends.',
   'Adding dimension and brightness, or a fashion colour, with less upkeep for balayage and ombre.',
   'Lightening can dry the hair; the stylist checks its condition and may suggest bond repair. A patch test is advised. Very dark or previously coloured hair may need more than one session.',
   'About 2.5 to 3 hours.', 'Balayage and ombre grow out softly and need less frequent touch-ups than highlights.',
   'Colour-safe shampoo, a purple shampoo if the stylist suggests for blondes, regular conditioning and heat protection.',
   'Highlights give a more defined look; balayage is softer and blended; ombre is a clear dark-to-light fade.'),

  ('Hydra facial', array['hydra facial','hydrafacial','hydrating facial','glow facial'], 'SKIN',
   array['Hydra facial','Brightening facial','Classic facial'],
   'A facial that cleanses, gently exfoliates, extracts and hydrates the skin in steps, for a fresh, plump and glowing look.',
   'Dull, dry or congested skin, and before events.',
   'Tell the therapist about active acne, very sensitive skin, recent peels or skin treatments, and any skin medication. For skin conditions, see a dermatologist.',
   'About 75 minutes.', 'The glow is usually best in the first days; regular sessions help keep skin in good condition.',
   'Avoid makeup for a few hours, use sunscreen, and avoid scrubs or strong actives for a day or two.',
   'A classic facial cleanses and relaxes; brightening and gold facials target a radiant look; the hydra facial focuses on deep hydration.'),

  ('Choosing a facial', array['facial','which facial','acne facial','gold facial','clean up','cleanup','de tan','tan removal','glow'], 'SKIN',
   array['Classic facial','Clean-up','Brightening facial','Gold facial','Acne treatment facial','De-tan face & neck','Hydra facial'],
   'A clean-up is a quick cleanse and exfoliation. A classic facial adds massage and a mask. Brightening and gold facials aim for radiance. The acne facial is for oily, breakout-prone skin. De-tan helps reduce the look of tanning.',
   'Clean-up for regular upkeep; brightening or gold before occasions; acne facial for oily skin.',
   'Active, painful or widespread acne, rashes or skin conditions need a dermatologist. Tell the therapist about allergies and skin medication.',
   'From 30 minutes (de-tan) to about 75 minutes (brightening, gold, hydra).', 'Often monthly, depending on skin type, as the therapist suggests.',
   'Use sunscreen and avoid scrubbing for a day or two.',
   null),

  ('Lash extensions and lash lift', array['lash extensions','eyelash extensions','classic lashes','volume lashes','russian volume','lash lift','lash refill'], 'LASH',
   array['Classic lash extensions','Volume lash extensions','Lash refill','Lash lift'],
   'Lash extensions are fine lashes attached one by one to your natural lashes. Classic means one extension per lash for a natural look; volume uses light fans for a fuller look. A lash lift curls your own lashes without extensions.',
   'Fuller, longer-looking lashes without mascara, or a natural curl with a lift.',
   'Not advised with eye infections or very sensitive eyes; tell us about allergies, as adhesive can irritate.',
   'Classic about 1.5 hours, volume about 2 hours, refill or lift about 1 hour.', 'Extensions shed with your natural lash cycle; refills are usually every few weeks.',
   'Keep lashes dry for the first day, avoid oil-based products near the eyes, do not rub or pull, and brush them gently.',
   'Classic looks natural, volume looks fuller and more dramatic, a lash lift uses only your own lashes.'),

  ('Nail extensions and gel polish', array['nail extensions','acrylic nails','gel nails','gel polish','nail art','fake nails','extension removal'], 'NAILS',
   array['Nail extensions','Gel polish','Nail art (per set)','Extension removal'],
   'Nail extensions add length and shape over your natural nails. Gel polish is a long-wearing colour on your own nails, set under a lamp. Nail art can be added on top.',
   'Extensions for length and shape; gel polish for chip-resistant colour on natural nails.',
   'Not advised over broken skin or nail infections. Removal should be done in the salon to protect your natural nails.',
   'Extensions about 1.5 hours, gel polish about 45 minutes, removal about 30 minutes.', 'Usually a few weeks before a refill or removal is needed.',
   'Wear gloves for cleaning, use cuticle oil, and do not pick or peel the product off.',
   'Extensions change length and shape; gel polish only colours your own nails.'),

  ('Ayurvedic treatments', array['ayurveda','ayurvedic','shirodhara','abhyanga','bhringraj','kumkumadi','oil massage'], 'AYUR',
   array['Shirodhara','Abhyanga head & shoulder massage','Bhringraj hair oil ritual','Kumkumadi Ayurvedic facial'],
   'Relaxing treatments inspired by Ayurveda: Shirodhara is a steady flow of warm oil on the forehead; Abhyanga is a warm-oil head and shoulder massage; the Bhringraj ritual nourishes hair and scalp; the Kumkumadi facial is for a radiant look.',
   'Relaxation, stress relief and nourishing hair and skin.',
   'These are relaxation treatments, not medical therapy. Tell us about pregnancy, high blood pressure, skin allergies or scalp problems before booking.',
   '40 to 60 minutes.', null,
   'Leave the oil in for a while if advised, and wash with a mild shampoo.',
   null)
  ) as x(topic, aliases, cat, rel, what, good, notfor, session, lasts, after, cmp)
  on conflict (org_id, topic) do nothing;
end $$;
