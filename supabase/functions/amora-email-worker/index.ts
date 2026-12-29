// Server-only. Deploy with --no-verify-jwt; authenticate with a dedicated random worker secret.
import { createClient } from "npm:@supabase/supabase-js@2";
const env=(name:string)=>{const v=Deno.env.get(name);if(!v)throw new Error("Missing "+name);return v;};
const copy:Record<string,[string,string]> = {
 welcome:["Welcome to AMORA 💗","Welcome! Your journey to meaningful connections begins today."],
 login:["New AMORA login","A password login to your account was detected. If this wasn't you, reset your password and contact support."],
 like:["Someone likes you ❤️","Someone is interested in getting to know you on AMORA."],
 match:["It's a match! 💞","You both liked each other. Open AMORA to start a conversation."],
 message:["You have a new message 💬","Someone is waiting to hear from you. Open AMORA to read your message."]
};
const constantEqual=(a:string,b:string)=>{const x=new TextEncoder().encode(a),y=new TextEncoder().encode(b);let d=x.length^y.length;for(let i=0;i<Math.max(x.length,y.length);i++)d|=(x[i]||0)^(y[i]||0);return d===0;};
Deno.serve(async(req)=>{
 if(req.method!=="POST")return new Response("Method not allowed",{status:405});
 const supplied=req.headers.get("x-amora-worker-secret")||"";
 if(!constantEqual(supplied,env("AMORA_WORKER_SECRET")))return new Response("Unauthorized",{status:401});
 const db=createClient(env("SUPABASE_URL"),env("SUPABASE_SERVICE_ROLE_KEY"),{auth:{persistSession:false}});
 const {data:jobs,error}=await db.rpc("amora_claim_email_jobs");
 if(error)return Response.json({error:"Claim failed"},{status:500});
 let sent=0,failed=0;
 for(const job of jobs||[]){
   let ok=false,err="";
   try{
     const {data,error}=await db.auth.admin.getUserById(job.recipient);
     if(error)throw error;
     const user=data.user;
     if(!user?.email||!user.email_confirmed_at)throw new Error("No confirmed email");
     const [subject,body]=copy[job.kind]||[];
     if(!subject)throw new Error("Unknown event");
     const url=env("AMORA_SITE_URL");
     const html='<div style="font-family:Arial,sans-serif;color:#392044"><h2 style="color:#a52675">AMORA</h2><h3>'+subject+'</h3><p>'+body+'</p><p><a href="'+url+'" style="background:#a52675;color:white;padding:12px 20px;border-radius:20px;text-decoration:none">Open AMORA</a></p><p style="color:#777;font-size:12px">Security alerts and account emails help protect your account. Optional social emails can be managed in AMORA once preferences are available.</p></div>';
     const response=await fetch("https://api.resend.com/emails",{method:"POST",headers:{"Authorization":"Bearer "+env("RESEND_API_KEY"),"Content-Type":"application/json","Idempotency-Key":"amora-job-"+job.job_id},body:JSON.stringify({from:env("AMORA_FROM_EMAIL"),to:[user.email],subject,html})});
     if(!response.ok)throw new Error("Resend HTTP "+response.status);
     ok=true;sent++;
   }catch(e){failed++;err=e instanceof Error?e.message:"Delivery failed";}
   const result=await db.rpc("amora_finish_email_job",{p_id:job.job_id,p_attempt:job.attempts,p_sent:ok,p_error:err||null});
   if(result.error)console.error("Finalize failed",job.job_id);
 }
 return Response.json({sent,failed});
});
