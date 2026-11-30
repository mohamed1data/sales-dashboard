// Supabase returns at most 1,000 rows per request. This loads ALL the rows of a query by asking page after page.
// usage: const rows = await fetchAll((from, to) => supabase.from('products').select('*').order('name').range(from, to));
export async function fetchAll(build, pageSize = 1000, maxPages = 50) {
  const out = [];
  for (let i = 0; i < maxPages; i++) {
    const { data, error } = await build(i * pageSize, (i + 1) * pageSize - 1);
    if (error) return { data: null, error };
    out.push(...data);
    if (data.length < pageSize) break;
  }
  return { data: out, error: null };
}
