const { createClient } = require('@supabase/supabase-js');
module.exports = async (req, res) => {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Method not allowed' });
  try {
    const token = (req.headers.authorization || '').replace(/^Bearer\s+/i, '');
    if (!token) return res.status(401).json({ error: 'Sign in is required.' });
    const supabase = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SERVICE_ROLE_KEY);
    const { data: { user }, error: authError } = await supabase.auth.getUser(token);
    if (authError || !user) return res.status(401).json({ error: 'Invalid session.' });
    const { order_id } = req.body || {};
    if (!order_id) return res.status(400).json({ error: 'Order ID is required.' });
    const { data: order, error } = await supabase.from('orders').select('*').eq('id', order_id).eq('user_id', user.id).single();
    if (error || !order) return res.status(404).json({ error: 'Order not found.' });
    if (order.payment_method !== 'online' || order.payment_status === 'paid' || order.status === 'cancelled' || order.stock_reserved !== true || !order.reservation_expires_at || new Date(order.reservation_expires_at).getTime() <= Date.now()) return res.status(400).json({ error: 'This order is no longer reserved for online payment. Please place a new order.' });
    if (!process.env.PAYSTACK_SECRET_KEY || !process.env.APP_URL) return res.status(500).json({ error: 'Payment gateway is not configured by the site administrator.' });
    const reference = `KERA_${order.id.replace(/-/g, '').slice(0, 20)}_${Date.now()}`;
    const response = await fetch('https://api.paystack.co/transaction/initialize', {
      method: 'POST', headers: { Authorization: `Bearer ${process.env.PAYSTACK_SECRET_KEY}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: order.customer_email, amount: Math.round(Number(order.total) * 100), currency: 'NGN', reference, callback_url: `${process.env.APP_URL.replace(/\/$/, '')}/?reference=${encodeURIComponent(reference)}`, metadata: { order_id: order.id, order_number: order.order_number, user_id: user.id } })
    });
    const result = await response.json();
    if (!response.ok || !result.status) return res.status(502).json({ error: result.message || 'Paystack could not initialize payment.' });
    const { error: updateError } = await supabase.from('orders').update({ paystack_reference: reference }).eq('id', order.id);
    if (updateError) return res.status(500).json({ error: 'Could not save payment reference.' });
    return res.status(200).json({ authorization_url: result.data.authorization_url });
  } catch (e) { console.error(e); return res.status(500).json({ error: 'Unexpected payment initialization error.' }); }
};
