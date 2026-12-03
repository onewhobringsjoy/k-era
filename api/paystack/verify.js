const { createClient } = require('@supabase/supabase-js');
module.exports = async (req, res) => {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Method not allowed' });
  try {
    const token = (req.headers.authorization || '').replace(/^Bearer\s+/i, '');
    if (!token) return res.status(401).json({ error: 'Sign in is required.' });
    const supabase = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SERVICE_ROLE_KEY);
    const { data: { user }, error: authError } = await supabase.auth.getUser(token);
    if (authError || !user) return res.status(401).json({ error: 'Invalid session.' });
    const { reference } = req.body || {};
    if (!reference) return res.status(400).json({ error: 'Payment reference is required.' });
    const { data: order, error } = await supabase.from('orders').select('*').eq('paystack_reference', reference).eq('user_id', user.id).single();
    if (error || !order) return res.status(404).json({ error: 'Matching order was not found.' });
    const response = await fetch(`https://api.paystack.co/transaction/verify/${encodeURIComponent(reference)}`, { headers: { Authorization: `Bearer ${process.env.PAYSTACK_SECRET_KEY}` } });
    const result = await response.json();
    const paidAmount = Number(result.data?.amount);
    if (!response.ok || !result.status || result.data?.status !== 'success' || result.data?.currency !== 'NGN' || paidAmount !== Math.round(Number(order.total) * 100)) {
      return res.status(400).json({ error: 'Payment could not be verified. If you were charged, contact K-ERA with your payment reference.' });
    }
    const { error: updateError } = await supabase.from('orders').update({ payment_status: 'paid', status: 'processing', paid_at: new Date().toISOString() }).eq('id', order.id);
    if (updateError) return res.status(500).json({ error: 'Payment verified but order update failed. Contact support.' });
    return res.status(200).json({ success: true, order_number: order.order_number });
  } catch (e) { console.error(e); return res.status(500).json({ error: 'Unexpected payment verification error.' }); }
};
