const crypto = require('crypto');
const { createClient } = require('@supabase/supabase-js');
const handler = async (req, res) => {
  if (req.method !== 'POST') return res.status(405).send('Method not allowed');
  try {
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const raw = Buffer.concat(chunks);
    const secret = process.env.PAYSTACK_SECRET_KEY;
    const signature = req.headers['x-paystack-signature'];
    if (!secret || !signature) return res.status(401).send('Unauthorized');
    const expected = crypto.createHmac('sha512', secret).update(raw).digest('hex');
    const suppliedBuffer = Buffer.from(String(signature));
    const expectedBuffer = Buffer.from(expected);
    if (suppliedBuffer.length !== expectedBuffer.length || !crypto.timingSafeEqual(suppliedBuffer, expectedBuffer)) return res.status(401).send('Invalid signature');
    const event = JSON.parse(raw.toString('utf8'));
    if (event.event !== 'charge.success') return res.status(200).send('Event ignored');
    const tx = event.data || {}, reference = tx.reference;
    if (!reference || tx.status !== 'success' || tx.currency !== 'NGN') return res.status(200).send('Not a successful NGN payment');
    const db = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SERVICE_ROLE_KEY);
    const { data: order, error } = await db.from('orders').select('id,total,payment_status').eq('paystack_reference', reference).single();
    if (error || !order) return res.status(200).send('Order not found');
    if (Number(tx.amount) !== Math.round(Number(order.total) * 100)) return res.status(400).send('Amount mismatch');
    if (order.payment_status !== 'paid') {
      const { error: updateError } = await db.from('orders').update({ payment_status: 'paid', status: 'processing', paid_at: new Date().toISOString() }).eq('id', order.id);
      if (updateError) return res.status(500).send('Could not update order');
    }
    return res.status(200).send('Webhook processed');
  } catch (e) { console.error(e); return res.status(500).send('Webhook error'); }
};
handler.config = { api: { bodyParser: false } };
module.exports = handler;
