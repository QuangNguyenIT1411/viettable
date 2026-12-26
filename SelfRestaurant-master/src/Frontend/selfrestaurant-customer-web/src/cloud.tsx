import React,{useEffect,useState} from 'react'
import {createRoot} from 'react-dom/client'
import './cloud.css'

const store=sessionStorage, id=()=>crypto.randomUUID()
const money=(v:number)=>Number(v).toLocaleString('vi-VN')+' đ'
const labels:Record<string,string>={PENDING:'Chờ nhận',CONFIRMED:'Đã nhận',PREPARING:'Đang làm',COOKING:'Đang nấu',READY:'Đã làm xong',SERVED:'Đã phục vụ',COMPLETED:'Hoàn tất',CANCELLED:'Đã hủy',CANCELED:'Đã hủy',DELIVERED:'Đã giao'}
const invitation=new URLSearchParams(location.hash.slice(1)).get('invite')
const scan=new URLSearchParams(location.search).get('code')
if(invitation) store.setItem('inv',invitation)
if(scan){store.removeItem('inv');store.setItem('scan',scan)}
history.replaceState(null,'','/app/customer/')

async function api(path:string,data?:any,key=id(),optional=false){
 const token=store.getItem('jwt')
 const res=await fetch('/api/mobile/v1/'+path,{method:data?'POST':'GET',headers:{
  ...(token?{Authorization:'Bearer '+token}:{}),...(data?{'Content-Type':'application/json','Idempotency-Key':key}:{})
 },body:data?JSON.stringify(data):undefined,cache:'no-store'})
 if(optional&&res.status===404)return null
 const result=await res.json().catch(()=>null)
 if(res.status===401&&token){store.removeItem('jwt');location.reload()}
 if(!res.ok) throw Error(result?.message||result?.title||(res.status===429?'Vui lòng chờ một lát rồi thử lại.':'Chưa xử lý được yêu cầu. Hãy thử lại.'))
 return result
}
function intent(name:string,body:any){
 const data=JSON.stringify(body)
 let saved=JSON.parse(store.getItem(name)||'null')
 if(saved?.data!==data){saved={data,key:id()};store.setItem(name,JSON.stringify(saved))}
 return saved.key
}
function App(){
 const [token,login]=useState(store.getItem('jwt')), [register,signup]=useState(false)
 const [table,seat]=useState<any>(),[code,setCode]=useState(store.getItem('scan')||'')
 const [cats,menu]=useState<any[]>([]),[cat,select]=useState(''),[orders,track]=useState<any[]>([])
 const [cart,update]=useState<Record<number,number>>({}),[page,show]=useState('menu')
 const [notice,tell]=useState(''),[busy,wait]=useState(false),[link,share]=useState('')
 const [quote,review]=useState<any>(),[payment,pay]=useState<any>(),[qr,display]=useState<any>()
 const inv=store.getItem('inv'), D='dining-sessions/'+table?.diningSessionId+'/'
 const dishes=cats.flatMap(c=>c.dishes), chosen=dishes.filter(d=>cart[d.dishId])
 const total=chosen.reduce((v,d)=>v+cart[d.dishId]*d.price,0)
 async function run(fn:()=>Promise<void>){
  if(busy)return
  wait(true);tell('')
  try{await fn()}catch(e:any){tell(e.message||'Mất kết nối, hãy thử lại.')}finally{wait(false)}
 }
 async function resume(){
  const active=await api('dining-sessions/active',undefined,id(),true)
  if(active){store.removeItem('inv');seat(active);return}
  if(inv){seat(await api('dining-sessions/invitation',{invite:inv}));return}
  seat(null)
 }
 useEffect(()=>{if(token)run(resume)},[token])
 async function viewPayment(p:any){
  pay(p);show('pay')
  if(p.method==='TRANSFER'&&p.status!=='SUCCEEDED')display(await api('payments/'+p.paymentId+'/transfer-qr'))
 }
 useEffect(()=>{
  if(!table)return
  let live=true
  run(async()=>{
   const data=await api('branches/'+table.branchId+'/menu')
   menu(data.categories)
   if(!inv){
    const current=await api(D+'active-payment',undefined,id(),true)
    if(current)await viewPayment(current.payment)
   }
  })
  async function refresh(){
   try{
    if(document.hidden)return
    if(payment){
     if(payment.status==='SUCCEEDED')return
     const p=await api('payments/'+payment.paymentId)
     if(live&&p.status!==payment.status){pay(p);display(null)}
    }else{
     const mine=await api('orders?scope=active')
     if(live)track(mine.filter((o:any)=>o.diningSessionId===table.diningSessionId))
    }
   }catch{if(live)tell('Không cập nhật được trạng thái. Đang thử lại…')}
  }
  refresh()
  const timer=setInterval(refresh,8000)
  return ()=>{live=false;clearInterval(timer)}
 },[table,payment?.paymentId,payment?.status])
 function change(d:any,by:number){update({...cart,[d.dishId]:Math.min(50,Math.max(0,(cart[d.dishId]||0)+by))})}
 function go(p:string){tell('');show(p);window.scrollTo(0,0)}
 async function submit(){
  const body={items:chosen.map(d=>({dishId:d.dishId,quantity:cart[d.dishId]})),...(inv?{invite:inv}:{})}
  const order=await api(D+'orders',body,intent('order-'+D,body))
  store.removeItem('order-'+D);update({});track([order,...orders.filter(o=>o.orderId!==order.orderId)]);go('orders')
 }
 async function checkout(){
  const current=await api(D+'active-payment',undefined,id(),true)
  if(current){await viewPayment(current.payment);return}
  const q=await api(D+'checkout/quote',{},id())
  review(q);go('pay')
 }
 async function confirm(){
  const q=quote.checkoutQuoteId
  const body={channel:'ONSITE',method:'TRANSFER',location:'TABLE'}
  const current=await api(D+'active-payment',undefined,id(),true)
  if(current){await viewPayment(current.payment);return}
  await api(D+'payment-request',{checkoutQuoteId:q},intent('ask-'+D,q))
  await viewPayment(await api('checkout/quotes/'+q+'/payments',body,intent('pay-'+D,q)))
 }
 return <><header><b>VietTable</b><span>{table?'Phiên #'+table.diningSessionId:'Gọi món tại bàn'}</span>{token&&<button onClick={()=>{store.clear();location.reload()}}>Đăng xuất</button>}</header>
 <main>{notice&&<aside role="alert">{notice}</aside>}
 <fieldset disabled={busy}>
 {!token?<section className="entry">
 <small>VIETTABLE / TẠI BÀN</small><h1>{register?'Tạo tài khoản':inv?'Bạn được mời gọi món':'Mời bạn dùng bữa'}</h1>
 <p>{scan?'Đã nhận mã bàn. ':''}Đăng nhập để xem món của bạn và theo dõi bếp.</p>
 <form onSubmit={e=>{e.preventDefault();const data=Object.fromEntries(new FormData(e.currentTarget));run(async()=>{
 const ret=await api('auth/'+(register?'register':'login'),register?{...data,email:data.username}:data)
 store.setItem('jwt',ret.accessToken);login(ret.accessToken)
 })}}>
 {register&&<><label>Họ tên<input required name="name" autoComplete="name"/></label><label>Điện thoại<input name="phoneNumber" type="tel" required pattern="0[0-9]{9}" placeholder="10 chữ số"/></label></>}
 <label>{register?'Email':'Email hoặc tên đăng nhập'}<input required name="username" type={register?'email':'text'} autoComplete="username"/></label>
 <label>Mật khẩu<input type="password" required name="password" autoComplete={register?'new-password':'current-password'} placeholder={register?'Từ 8 ký tự, có chữ hoa, chữ thường, số và ký hiệu':''}/></label>
 <button className="primary">{register?'Đăng ký':'Đăng nhập'}</button></form>
 <button onClick={()=>{signup(!register);tell('')}}>{register?'Đã có tài khoản? Đăng nhập':'Chưa có tài khoản? Đăng ký'}</button></section>:
 !table?<section className="entry"><small>BẮT ĐẦU</small><h1>Mở bàn</h1>
 <p>Dùng camera điện thoại quét mã QR trên bàn hoặc nhập mã bên dưới. Nếu đã có người mở bàn, hãy nhờ họ gửi liên kết mời.</p>
 <input aria-label="Mã bàn" placeholder="Mã QR của bàn" value={code} onChange={e=>setCode(e.target.value)}/>
 <button className="primary" disabled={!code.trim()} onClick={()=>run(async()=>{
 const qrCode=code.trim();const s=await api('check-ins/walk-in',{qrCode},intent('walk',qrCode))
 store.removeItem('walk');store.removeItem('scan');store.removeItem('inv');seat(s)
 })}>Mở phiên và xem thực đơn</button></section>:
 <>
 {!payment&&<nav><button className={page==='menu'?'active':''} onClick={()=>go('menu')}>Thực đơn</button><button className={page==='orders'?'active':''} onClick={()=>go('orders')}>Món đã gọi</button>
 {!inv&&<button disabled={!!chosen.length} onClick={()=>run(checkout)}>Thanh toán</button>}</nav>}
 {page==='menu'&&<><div className="row"><h1>Thực đơn</h1>{!inv&&<button onClick={()=>run(async()=>{
 const t=await api(D+'invite',{});const url=location.origin+'/app/customer/#invite='+t.invite
 share(url);await navigator.clipboard.writeText(url)
 })}>Mời khách cùng bàn ↗</button>}</div>
 {link&&<section>Liên kết mời có hiệu lực tối đa 3 giờ. Chỉ gửi cho người cùng bàn.<input readOnly value={link} onFocus={e=>e.target.select()}/></section>}
 <div className="list">{['',...cats.map(c=>c.name)].map(c=><button key={c} className={cat===c?'active':''} onClick={()=>select(c)}>{c||'Tất cả'}</button>)}</div>
 <div className="grid">{cats.filter(c=>!cat||c.name===cat).flatMap(c=>c.dishes).map((d:any)=><article key={d.dishId}>
 {d.image&&<img loading="lazy" alt="" src={d.image} onError={e=>e.currentTarget.hidden=true}/>}
 <div><h3>{d.name}</h3><p>{d.description}</p><div className="row"><strong>{money(d.price)}</strong><div>
 {cart[d.dishId]>0&&<><button aria-label={'Bớt '+d.name} onClick={()=>change(d,-1)}>−</button> {cart[d.dishId]} </>}
 <button disabled={!d.available} aria-label={'Thêm '+d.name} className="active" onClick={()=>change(d,1)}>{d.available?'+':'Hết món'}</button></div></div></div></article>)}</div>
 {!!chosen.length&&<footer><button className="primary" onClick={()=>run(submit)}>Gửi bếp · {chosen.reduce((v,d)=>v+cart[d.dishId],0)} món · {money(total)}</button></footer>}</>}
 {page==='orders'&&<><h1>Món của bạn</h1>{!orders.length&&<p>Chưa có món đang phục vụ.</p>}{orders.map(o=><section key={o.orderId}><small>ĐƠN #{o.orderId}</small>{o.items.map((i:any)=><div key={i.itemId} className="row"><p>{i.quantity} × {i.dishName}</p><strong>{labels[i.status]||i.status}</strong></div>)}<b>{money(o.subtotal)}</b></section>)}
 <button className="primary" onClick={()=>go('menu')}>Gọi thêm món</button>{inv&&<p>Người mở bàn sẽ thanh toán chung cho cả bàn.</p>}</>}
 {page==='pay'&&<section className="entry"><h1>{payment?.status==='SUCCEEDED'?'Đã thanh toán':'Thanh toán cả bàn'}</h1>
 {payment?.status==='SUCCEEDED'?<><p>Cảm ơn bạn đã dùng bữa tại VietTable.</p><button onClick={()=>location.reload()}>Hoàn tất</button></>:
 payment?<><strong>{money(payment.amount)}</strong>
 {qr&&<><aside>{qr.bankName}</aside><img className="qr" alt="VietQR" src={'data:image/png;base64,'+qr.qrPngBase64}/><p>Nội dung · {qr.content}</p></>}
 <p>{qr?.autoConfirm?'Đang chờ ngân hàng xác nhận.':'Đang chờ thu ngân xác nhận.'}</p></>:
 quote&&<><p>Tổng cộng, gồm các đợt gọi món của cả bàn</p><h2>{money(quote.totalAmount)}</h2>
 <aside>VietQR thử nghiệm. Không chuyển tiền thật. Nhờ thu ngân xác nhận khi trình diễn.</aside>
 <button className="primary" onClick={()=>run(confirm)}>Yêu cầu thanh toán VietQR</button></>}</section>}
 </>}
 </fieldset></main></>
}
createRoot(document.getElementById('root')!).render(<App/>)
