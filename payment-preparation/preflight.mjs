/*
 * OFFLINE sandbox contract, NOT a deployed server/PG integration.
 * This module performs arithmetic and state checks only; never calls a PG or
 * changes any DB row. An eventual trusted server must fetch and authenticate
 * provider receipts, persist unique identifiers under a transaction lock, and
 * verify buyer ownership before invoking this contract. Never accept receipt
 * data from a browser or a webhook as authenticated data.
 */
const whole=(x)=>Number.isSafeInteger(x)&&x>=0;
const code=(v)=>typeof v==='string'&&v.length>=1&&v.length<=200&&!/[\u0000-\u001f\u007f]/.test(v);
const providers=new Set(['toss','portone']);
const deny=(reason)=>Object.freeze({decision:'review',reason});
export function snapshotQuote(trade,config){
 if(config?.mode!=='sandbox'||!providers.has(config.provider)||!code(config.merchant)||!code(config.orderId))throw Error('sandbox configuration required');
 if(trade?.preview_match!==true||!code(trade.id)||!whole(trade.price)||trade.price===0||!whole(trade.buyer_inspection_fee)||!whole(trade.buyer_shipping_fee)||!whole(trade.seller_inspection_fee)||trade.seller_inspection_fee>trade.price||!whole(trade.fee_policy_revision)||trade.fee_policy_revision===0||typeof trade.fee_beta_mode!=='boolean'||(trade.fee_beta_mode&&trade.seller_inspection_fee!==0))throw Error('invalid server trade fee snapshot');
 let amount=trade.price+trade.buyer_inspection_fee+trade.buyer_shipping_fee;
 if(!whole(amount)||amount===0)throw Error('invalid payment total');
 return Object.freeze({mode:'sandbox',provider:config.provider,merchant:config.merchant,orderId:config.orderId,tradeId:trade.id,currency:'KRW',amount,sellerAmount:trade.price-trade.seller_inspection_fee,feeRevision:trade.fee_policy_revision});
}
export function inspectSandboxReceipt(quote,receipt,current){
 if(quote?.mode!=='sandbox'||receipt?.mode!=='sandbox'||current?.mode!=='sandbox')return deny('live_or_unknown_environment');
 if(!providers.has(quote.provider)||quote.provider!==receipt.provider||!code(quote.merchant)||quote.merchant!==receipt.merchant||!code(quote.orderId)||quote.orderId!==receipt.orderId||!code(quote.tradeId)||current.tradeId!==quote.tradeId)return deny('identifier_mismatch');
 if(quote.currency!=='KRW'||receipt.currency!==quote.currency||!whole(quote.amount)||quote.amount===0||!whole(receipt.amount)||quote.amount!==receipt.amount||!whole(receipt.refundedAmount)||receipt.refundedAmount>quote.amount||!code(receipt.paymentId))return deny('amount_or_currency_mismatch');
 if(!whole(receipt.refundedAmount)||!['paid','refunded'].includes(receipt.status))return deny('not_final');
 if(current.paymentId!=null&&current.paymentId!==receipt.paymentId)return deny('payment_identifier_conflict');
 if(receipt.status==='paid'&&receipt.refundedAmount===0){
  if(current.state==='awaiting_payment'&&current.paymentId==null)return Object.freeze({decision:'candidate_pay',paymentId:receipt.paymentId});
  if(current.state==='paid'&&current.paymentId===receipt.paymentId)return Object.freeze({decision:'no_change',reason:'already_recorded'});
  return deny('unexpected_payment_state');
 }
 if(receipt.status==='refunded'&&receipt.refundedAmount===quote.amount&&current.paymentId===receipt.paymentId){
  if(current.state==='refunded'&&current.settled===false)return Object.freeze({decision:'no_change',reason:'already_recorded'});
  if(['paid','refund_requested'].includes(current.state)&&current.settled===false&&current.beforeOutbound===true&&current.refundAuthorized===true)return Object.freeze({decision:'candidate_refund',paymentId:receipt.paymentId});
  return deny('refund_state_or_authorization');
 }
 return deny('partial_or_inconsistent_refund');
}
