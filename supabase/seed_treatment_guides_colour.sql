-- Hair colour entries for the treatment guide (6 Dec 2026). ALL ARE DRAFTS: the owner approves each one first.
-- Based on studio25salons.com colour pages (Global Hair Colour, Balayage, Highlights, Men Hair Colour):
-- shades offered, consultation-first approach, aftercare. Durations match the service list. No prices, no brand claims.
do $$
declare v_org uuid := '00000000-0000-0000-0000-000000000025'; v_src text := 'Starter draft, colour (Claude, 6 Dec 2026, from studio25salons.com colour pages) — review before approving';
begin
  insert into public.treatment_guides (org_id, topic, aliases, service_category, related_services, what_it_is, good_for, not_for, session, lasts, aftercare, compare, status, source)
  select v_org, x.topic, x.aliases, 'COLOUR', x.rel, x.what, x.good, x.notfor, x.session, x.lasts, x.after, x.cmp, 'draft', v_src
  from (values
  ('Choosing a hair colour shade',
   array['which colour suits me','kaunsa colour','shade','colour shade','colour suggestion','brown','burgundy','copper','caramel','honey','ash','chocolate','wine colour'],
   array['Global hair colour','Highlights','Balayage','Ombre'],
   'The right shade depends on your natural hair colour, skin tone, hair condition, colour history and how much upkeep you want. Popular choices here include chocolate and caramel brown, copper, red, burgundy and deep dark shades for all-over colour, and caramel, honey, ash or blonde tones for balayage and highlights.',
   'Anyone wanting a fresh look, more warmth or depth, or a bold change.',
   'Very dark or previously coloured hair may not reach a light shade in one sitting. The stylist checks your hair and colour history first.',
   'Starts with a colour consultation; the colour service then takes about 2 to 3 hours depending on the technique.', null,
   null,
   'Warm tones (copper, caramel, honey) add richness; cool tones (ash) reduce warmth. The stylist suggests shades after seeing your hair and skin tone in person.'),

  ('Grey coverage and grey blending',
   array['grey hair','gray hair','safed baal','white hair','grey coverage','grey blending','salt and pepper','premature grey','baal safed'],
   array['Global hair colour','Root touch-up','Men''s hair colour'],
   'Grey coverage colours the grey hair to one even shade. Grey blending softens the grey so it mixes with your natural colour instead of looking solid, for a more natural result with gentler regrowth.',
   'Covering greys fully, or a natural-looking, low-maintenance soften for men and women.',
   'A patch test is advised before colour. Tell us about recent mehendi or henna, scalp problems, allergies or pregnancy.',
   'About 2 hours for full colour, about 1 hour for a root touch-up, about 45 minutes for men''s colour.',
   'Full grey coverage shows regrowth sooner and usually needs a root touch-up every few weeks; blending grows out more softly.',
   'Use colour-safe shampoo, wash with lukewarm water, and book root touch-ups as the stylist suggests.',
   'Coverage gives a solid, uniform colour; blending gives a softer, natural mix of grey and colour.'),

  ('Men''s hair colour and beard colour',
   array['men colour','mens hair colour','gents colour','beard colour','dadhi colour','moustache colour','men grey','men highlights'],
   array['Men''s hair colour','Beard colour','Highlights'],
   'Colour for men can cover greys, blend them for a natural look, add subtle highlights, or change the shade fully. Beard colour evens out or darkens the beard to match the hair.',
   'Covering or softening grey hair and beard, or a refreshed, more modern look.',
   'Skin on the face can be sensitive, so a patch test is advised, especially for beard colour. Not advised on broken or irritated skin.',
   'About 45 minutes for hair colour, about 20 minutes for beard colour.',
   'Grey coverage needs regular touch-ups as hair and beard grow; blending and highlights are more flexible.',
   'Use products for colour-treated hair and a gentle beard wash; avoid very hot water.',
   'Grey coverage is solid and uniform; grey blending is softer and more natural.'),

  ('Root touch-up and colour maintenance',
   array['root touch up','roots','regrowth','touch up','colour refresh','kitne din me colour','colour maintenance','root colour'],
   array['Root touch-up','Global hair colour','Hair gloss'],
   'A root touch-up colours only the new growth near the scalp to match the rest of your coloured hair. The lengths can be refreshed with a gloss or toner when they fade.',
   'Keeping grey coverage or all-over colour looking even between full colour services.',
   'Tell us if you used box colour or mehendi at home since your last visit, as it can change the result.',
   'About an hour.',
   'Most people need roots done every few weeks, depending on how fast hair grows and how much grey there is.',
   'Colour-safe shampoo, less heat, and protection from sun and chlorine help colour last longer.',
   'A root touch-up treats only new growth; global colour treats all the hair; a gloss refreshes tone and shine on the lengths.'),

  ('Hair gloss and toner',
   array['gloss','hair gloss','toner','toning','brassy','orange tone','yellow tone','colour refresh','shine treatment'],
   array['Hair gloss'],
   'A gloss or toner is a light colour treatment that adds shine and corrects the tone of coloured or lightened hair, for example reducing unwanted orange or yellow (brassiness) after highlights or balayage.',
   'Refreshing faded colour, adding shine, and keeping blonde, caramel or ash tones looking fresh between colour services.',
   'The stylist checks your colour first; a gloss refreshes tone but does not make hair lighter or cover greys fully.',
   'About 45 minutes.',
   'Usually a few weeks, fading gradually with washing.',
   'Colour-safe shampoo; a purple shampoo for blondes if the stylist recommends it.',
   'A gloss or toner changes tone and adds shine; colour or lightening changes how light or dark the hair is.'),

  ('Fashion colours',
   array['fashion colour','fashion colours','pink hair','purple hair','blue hair','red streaks','colour streaks','funky colour','pastel','vivid colour'],
   array['Fashion colour streaks','Highlights'],
   'Bold or creative shades such as pink, red, purple or blue, as streaks, sections or highlights.',
   'Making a statement or trying a creative look without colouring all the hair.',
   'On dark hair, the strands usually need lightening first for the colour to show, which can dry the hair. Patch test advised. Tell us about recent chemical treatments.',
   'About 1.5 hours for streaks; longer if lightening is needed first.',
   'Bright fashion shades fade faster than natural shades, often within a few weeks, especially pastels.',
   'Wash in cool water, use colour-safe shampoo, wash less often, and avoid chlorine and strong sun.',
   'Fashion colours are bright and fade faster; natural shades last longer and grow out more softly.'),

  ('Lightening and bleach',
   array['bleach','lightening','blonde','go lighter','pre lightening','black to blonde','light brown','hair lightener'],
   array['Highlights','Balayage','Ombre','Fashion colour streaks','Bond-repair treatment'],
   'Lightening (bleach) lifts the natural or existing colour so hair can go lighter, for blonde, caramel or fashion shades. It is usually done on sections, as in highlights or balayage, and then toned to the final shade.',
   'Going noticeably lighter, or preparing hair for blonde, ash or fashion colours.',
   'Lightening is the strongest colour process and can dry or weaken hair; very dark, previously coloured or damaged hair may need more than one session. The stylist checks condition first and may add bond repair. Patch test advised.',
   'Usually part of a 2.5 to 3 hour highlights, balayage or ombre service.',
   'Lightened hair stays light; the tone is refreshed with a gloss or toner.',
   'Use bond-repair or nourishing care as the stylist suggests, colour-safe shampoo, heat protection, and regular trims.',
   'Lightening makes hair lighter; colour on its own mostly adds or darkens tone; a toner fine-tunes the shade after lightening.'),

  ('Ammonia-free hair colour',
   array['ammonia free','ammonia-free','no ammonia','safe colour','mild colour','natural colour'],
   array['Global hair colour','Root touch-up'],
   'Ammonia-free colours use a different ingredient to open the hair, so they have a milder smell. They are still chemical hair colours, so the same care and patch test apply.',
   'Clients who prefer a milder-smelling colour, or want a gentler option for darker or similar shades.',
   'Ammonia-free does not mean allergy-free: a patch test is still advised. It may not lift as many shades lighter or cover very resistant greys as fully. Ask the branch which colour ranges are available.',
   'Similar to regular colour: about 2 hours for global colour.', 'Similar to regular colour, depending on hair and aftercare.',
   'Colour-safe shampoo, lukewarm water and sun protection.',
   'Regular colour can lift more and cover stubborn greys strongly; ammonia-free is milder-smelling with similar care needs. The stylist recommends the best option for your goal.'),

  ('Mehendi, henna and hair colour',
   array['mehendi','mehndi','henna','heena','kali mehendi','black henna','indigo','after mehendi colour'],
   array['Global hair colour','Highlights','Balayage'],
   'Mehendi or henna coats the hair and can affect how salon colour takes, sometimes giving uneven or unexpected tones, especially when going lighter.',
   'Clients who use mehendi and want to switch to salon colour or add highlights.',
   'Tell the stylist if you have used mehendi, henna or "black henna" in recent months; the stylist may do a strand test first, and some looks may not be possible straight away. Black henna products can contain strong dyes, so a patch test is advised.',
   'Starts with a consultation and strand test where needed.', null,
   null,
   'Mehendi is a plant-based coating; salon colour works inside the hair. Mixing them needs the stylist''s check first.'),

  ('Hair colour safety and patch test',
   array['patch test','allergy','colour allergy','skin test','is colour safe','pregnancy colour','colour during pregnancy','itching after colour','scalp burning'],
   array['Global hair colour','Root touch-up','Highlights','Men''s hair colour','Beard colour'],
   'Hair colours can cause allergic reactions in some people, even after earlier colours went well, so a patch test is advised before colouring, usually 48 hours before, especially first-time or after a long gap.',
   'Anyone colouring for the first time, after a gap, switching products, or with sensitive skin.',
   'If you have had a reaction to hair colour or black henna before, tell us; colour may not be suitable. For pregnancy, a scalp condition, or itching, burning or swelling after colour, please speak to your doctor.',
   'A patch test takes a few minutes at the branch.', null,
   null,
   null),

  ('Hair colour aftercare and fading',
   array['colour fading','colour fade','colour care','after colour','colour wash','how to maintain colour','colour last longer','colour dull'],
   array['Global hair colour','Highlights','Balayage','Hair gloss'],
   'Colour fades a little with every wash, heat styling, sun and chlorine. The right home care keeps it richer and shinier for longer.',
   'Anyone with coloured, highlighted or balayage hair.',
   null,
   null, 'Depends on the shade (reds and fashion colours fade fastest) and on aftercare.',
   'Use colour-safe, sulphate-free shampoo and conditioner, wash with lukewarm or cool water, wash less often, use a heat protectant, cover hair in strong sun, and rinse after swimming. A gloss refreshes faded tone.',
   null),

  ('Colour correction',
   array['colour correction','colour went wrong','patchy colour','uneven colour','orange hair','green tint','box colour mistake','fix my colour'],
   array['Global hair colour','Hair gloss','Bond-repair treatment'],
   'Colour correction fixes uneven, patchy, too-dark, brassy or unwanted colour, often from box colour or earlier services. It may combine removing, lightening, toning and treating the hair.',
   'Hair with uneven or unwanted colour that needs a professional fix.',
   'Correction always starts with an in-person consultation and may need more than one session to protect the hair. If a colour done at Studio 25 is not right, MIRA connects you to the branch manager.',
   'Decided after the consultation; it can be a longer appointment.', null,
   'Follow the stylist''s plan, including bond repair or nourishing treatments between sessions.',
   null)
  ) as x(topic, aliases, rel, what, good, notfor, session, lasts, after, cmp)
  on conflict (org_id, topic) do nothing;

  -- Use the website's shade list in the existing global colour draft (only while it is still a draft)
  update public.treatment_guides set
    what_it_is = 'Colour applied to all the hair for one even shade, to refresh dull colour, cover greys or change your look. Popular shades include chocolate and caramel brown, copper, red, burgundy and deep dark shades, or a custom shade chosen with the stylist. Root touch-up colours only the new growth.',
    updated_at = now()
  where org_id = v_org and topic = 'Global hair colour' and status = 'draft';
end $$;
