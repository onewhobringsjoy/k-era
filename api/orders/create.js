const { createClient } = require('@supabase/supabase-js');
module.exports = async (req, res) => {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Method not allowed' });
  try {
    const token = (req.headers.authorization || '').replace(/^Bearer\s+/i, '');
    if (!token) return res.status(401).json({ error: 'Sign in is required.' });
    const db = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SERVICE_ROLE_KEY);
    const { data: { user }, error: authError } = await db.auth.getUser(token);
    if (authError || !user) return res.status(401).json({ error: 'Invalid session.' });
    const body = req.body || {};
    const { customer_name, customer_email, customer_phone, delivery_method, delivery_address, payment_method, customer_note, items } = body;
    if (!customer_name || !customer_email || !customer_phone || !Array.isArray(items) || !items.length) return res.status(400).json({ error: 'Please provide customer details and at least one item.' });
    if (!['delivery','pickup'].includes(delivery_method) || !['online','pickup'].includes(payment_method)) return res.status(400).json({ error: 'Invalid delivery or payment method.' });
    if (payment_method === 'pickup' && delivery_method !== 'pickup') return res.status(400).json({ error: 'Payment on pickup is only available for store pickup.' });
    if (delivery_method === 'delivery' && !String(delivery_address || '').trim()) return res.status(400).json({ error: 'Delivery address is required.' });
    if (items.length > 30) return res.status(400).json({ error: 'Too many different products in one order.' });
    if (items.some(i => !i.product_id || typeof i.size !== 'string' || !i.size.trim() || typeof i.color !== 'string' || !i.color.trim() || !Number.isInteger(Number(i.quantity)) || Number(i.quantity) < 1 || Number(i.quantity) > 20)) return res.status(400).json({ error: 'Invalid product, size or quantity.' });
    // Combine repeated product lines before stock validation. The database trigger
    // performs the authoritative atomic reservation to prevent race conditions.
    const requestedByProduct = new Map();
    for (const item of items) requestedByProduct.set(item.product_id, (requestedByProduct.get(item.product_id) || 0) + Number(item.quantity));
    if ([...requestedByProduct.values()].some(qty => qty > 20)) return res.status(400).json({ error: 'The combined quantity for a product cannot exceed 20.' });
    const ids = [...new Set(items.map(i => i.product_id))];
    const { data: products, error: productError } = await db.from('products').select('id,name,sku,price,stock,is_active,sizes,colors').in('id', ids);
    if (productError) throw productError;
    const productMap = new Map((products || []).map(p => [p.id,p]));
    let subtotal = 0; const snapshot = [];
    for (const item of items) {
      const product = productMap.get(item.product_id);
      if (!product || !product.is_active) return res.status(400).json({ error: 'A selected product is unavailable. Refresh the shop and try again.' });
      if (product.sizes?.length && !product.sizes.includes(item.size)) return res.status(400).json({ error: `Size ${item.size} is unavailable for ${product.name}.` });
      const availableColors = String(product.colors || '').split(',').map(c => c.trim()).filter(Boolean);
      const selectedColor = String(item.color || '').trim();
      if (availableColors.length && !availableColors.some(c => c.toLowerCase() === selectedColor.toLowerCase())) return res.status(400).json({ error: `Colour ${selectedColor} is unavailable for ${product.name}.` });
      if (!availableColors.length && selectedColor !== 'Default') return res.status(400).json({ error: `Please refresh and select the available colour for ${product.name}.` });
      const unitPrice = Number(product.price);
      if (!Number.isFinite(unitPrice) || unitPrice <= 0) return res.status(400).json({ error: `${product.name} has an invalid price and cannot be ordered.` });
      const line = unitPrice * Number(item.quantity); subtotal += line;
      const skuPart = value => String(value || 'NA').normalize('NFKD').replace(/[^a-zA-Z0-9]+/g, '-').replace(/^-|-$/g, '').toUpperCase().slice(0, 10) || 'NA';
      const variantSku = `${product.sku || 'KER-PENDING'}-${skuPart(availableColors.length ? availableColors.find(c => c.toLowerCase() === selectedColor.toLowerCase()) : 'NA')}-${skuPart(item.size)}`;
      snapshot.push({ product_id: product.id, product_sku: product.sku || null, variant_sku: variantSku, name: product.name, unit_price: unitPrice, color: availableColors.length ? availableColors.find(c => c.toLowerCase() === selectedColor.toLowerCase()) : 'Not specified', size: item.size, quantity: Number(item.quantity), line_total: line });
    }
    const orderNumber = `KER-${Date.now().toString().slice(-9)}-${Math.floor(Math.random()*90+10)}`;
    const order = { user_id: user.id, order_number: orderNumber, customer_name: String(customer_name).trim().slice(0,120), customer_email: String(customer_email).trim().slice(0,254), customer_phone: String(customer_phone).trim().slice(0,40), delivery_method, delivery_address: delivery_method === 'delivery' ? String(delivery_address).trim().slice(0,1000) : null, payment_method, subtotal, delivery_fee: 0, total: subtotal, status: payment_method === 'pickup' ? 'awaiting_pickup_payment' : 'pending_payment', payment_status: payment_method === 'pickup' ? 'unpaid' : 'pending', customer_note: String(customer_note || '').trim().slice(0,1000), items: snapshot };
    const { data: created, error: insertError } = await db.from('orders').insert(order).select('id,order_number,total,payment_method').single();
    if (insertError) {
      if (/insufficient stock/i.test(insertError.message || '')) return res.status(409).json({ error: 'One or more products no longer have enough stock. Please refresh your cart.' });
      throw insertError;
    }
    return res.status(201).json({ order: created });
  } catch (e) { console.error(e); return res.status(500).json({ error: e.message || 'Could not create order.' }); }
};
