// Counts what each device or library makes in a day, so that one gone wrong, or
// in the wrong hands, can't fill the store.
//
// counts reads and writes the counts, which stay apart from what they count.
// The store refuses a write over a count it hasn't shown, so requests sent
// together all count. False when this one is over the most for a day.
export async function counted(maker, most, counts) {
  const path = `made/${maker}`;
  const day = new Date().toISOString().slice(0, 10);
  for (let tries = 0; tries < 5; tries++) {
    const saved = await counts.read(path);
    const last = saved ? JSON.parse(saved.data) : {};
    const count = last.day === day ? last.count + 1 : 1;
    if (count > most) return false;
    if (await counts.write(path, JSON.stringify({ day, count }), saved?.version ?? null)) return true;
  }
  return false;
}
