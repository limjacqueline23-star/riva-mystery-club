# RIVa Mystery Club — deployment starter

A mobile-first React + Vite + Supabase starter for private, invite-code social-deduction rooms.
The UI includes six language selectors (English, Simplified Chinese, Japanese, Indonesian,
Malay and Turkish), room creation/join, roster, host start action, secret-word panel, voting UI,
and Supabase Realtime subscriptions.

## Important security status
This is a **starter scaffold, not production-ready multiplayer software yet**. Do not use it
with real private words or a public event until the security checklist below is completed.
The current UI stores the player identity locally in component state, and the SQL `get_my_secret`
and `cast_impostor_vote` expect a trusted `x-riva-player-id` request header that the browser
client does not yet set. The current schema also exposes room/player roster rows to anonymous
readers to make the starter lobby refresh straightforward. That is not suitable for private
production rooms. The SQL comments flag this intentionally.

For production:
1. Add Supabase Auth anonymous sign-in for each browser session, or issue a cryptographically
   random player session token from a server-side Edge Function.
2. Store only a hash of the session token in the database. Validate it server-side for every
   player-specific RPC. Never trust a player UUID supplied by the browser.
3. Move `get_my_secret`, `cast_impostor_vote`, `create_private_room`, `join_private_room`,
   and `start_impostor_game` behind hardened Edge Functions or RPCs that verify `auth.uid()`
   and room membership/role. Never expose service-role keys in the browser.
4. Replace broad SELECT policies with membership-checked RLS. Revoke direct access to
   `round_secrets` and `round_votes`; publish only safe room state. Use a server function to
   reveal results after voting ends.
5. Add a host/admin RPC to transition `discussion` → `voting`, plus timeout handling and
   tie-breaking. Add admin assignment/removal and reconnect support.
6. Run the SQL security tests with two unrelated users and verify neither can read another
   player's secret, private roster, or votes.

## Local development
1. Create a Supabase project at https://supabase.com/dashboard.
2. In SQL Editor, run `supabase/schema.sql`.
3. In Project Settings → API, copy the Project URL and publishable/anon key.
4. Copy `.env.example` to `.env` and fill in those two values.
5. Run:
   ```bash
   npm install
   npm run dev
   ```
6. Open the local URL printed by Vite.

## Deploy to Vercel
1. Push this folder to a private GitHub repository.
2. Import the repository at https://vercel.com/new.
3. Add `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` in Vercel Environment Variables.
4. Deploy. Vite builds to `dist/`.

## Game defaults to decide before launch
- 100-player maximum; recommended impostor count: one per 8–10 players.
- For 100 players, consider 8–12 impostors.
- Suggested phases: lobby → secret word → discussion → voting → reveal.
- Add a host-controlled discussion timer and voting timer.
- Use a word-pair catalogue localized into all six languages.

## Project files
- `src/App.tsx`: lobby and game UI, language strings, Supabase client and realtime listeners.
- `src/style.css`: responsive purple fantasy theme.
- `supabase/schema.sql`: initial database tables and RPC starter.
- `.env.example`: browser-safe Supabase configuration placeholders.

## Environment variables
Only the Supabase project URL and publishable/anon key belong in this Vite client.
Never put a Supabase service-role key in `VITE_*` variables or client-side code.
