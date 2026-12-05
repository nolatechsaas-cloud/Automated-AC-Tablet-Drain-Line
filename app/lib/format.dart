const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String clock(DateTime t) {
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
}

String date(DateTime? t) => t == null ? 'never' : '${_months[t.month - 1]} ${t.day}, ${t.year}';

String dateTime(DateTime? t) {
  if (t == null) return 'never';
  final now = DateTime.now();
  final sameDay = t.year == now.year && t.month == now.month && t.day == now.day;
  final y = now.subtract(const Duration(days: 1));
  final yesterday = t.year == y.year && t.month == y.month && t.day == y.day;
  final tm = now.add(const Duration(days: 1));
  final tomorrow = t.year == tm.year && t.month == tm.month && t.day == tm.day;
  if (sameDay) return 'today ${clock(t)}';
  if (yesterday) return 'yesterday ${clock(t)}';
  if (tomorrow) return 'tomorrow ${clock(t)}';
  return '${_months[t.month - 1]} ${t.day}, ${clock(t)}';
}

String ago(DateTime? t) {
  if (t == null) return 'never';
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 48) return '${d.inHours} h ago';
  return '${d.inDays} days ago';
}

String inDays(DateTime? t) {
  if (t == null) return 'not set';
  final d = t.difference(DateTime.now());
  if (d.isNegative) return 'due now';
  if (d.inHours < 24) return 'in ${d.inHours} h';
  return 'in ${(d.inHours / 24).round()} days';
}
