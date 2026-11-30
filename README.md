# Majority Wins — multiplayer MVP

A browser party game prototype: create a room, invite friends with a room code/link, vote A/B, predict the room majority, and compete on the scoreboard.

## Included
- Responsive React/Vite frontend
- 20 question bank (10 shuffled per game)
- Nicknames and emoji avatars
- Public room codes and invite URL
- Supabase-backed room and player state with Realtime updates
- Secret vote submissions and host reveal
- Majority scoring (2 vote points + 1 prediction point); tie round scoring (1 + 1)
- 10-question game, final standings, rematch

## Run locally
1. Install Node.js 20+.
2. Copy `.env.example` to `.env` and fill the Supabase project URL and anon key.
3. Run the SQL in `supabase.sql` using Supabase SQL Editor.
4. Run `npm install`, then `npm run dev`.

## Deploy
1. Push this project to a GitHub repository.
2. Import the repository into Vercel.
3. Add `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` as Vercel environment variables.
4. Deploy. The resulting Vercel URL is public; invite friends using the room invite button.

## Prototype notes
This is an MVP intended for casual play. The room host controls game progression, and the Supabase anonymous key is designed to be public in the browser. The SQL uses security-definer RPCs for mutations and keeps host tokens and vote rows out of public table reads. Before a larger public launch, add abuse/rate limiting, room cleanup, host migration, reconnect handling, and stronger anti-cheat / input validation.
