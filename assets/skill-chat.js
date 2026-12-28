(()=>{
 const root=document.getElementById("skillChat"),toggle=document.getElementById("skillChatToggle"),close=document.getElementById("skillChatClose"),messages=document.getElementById("skillChatMessages"),form=document.getElementById("skillChatForm"),input=document.getElementById("skillChatInput");
 const quick=document.getElementById("skillChatQuick"),consent=document.getElementById("skillChatConsent");let busy=false;const history=[];
 const answers={
  "Packages":"Starter, Professional आणि Premium हे package options आहेत. Website वरील Explore Packages section मध्ये details पाहा.",
  "Registration":"Sign Up करा, package निवडा आणि website वरील payment instructions follow करा. Payment submit केल्यानंतर admin verification आवश्यक आहे.",
  "Referral Support":"Referral किंवा payment समस्या असल्यास Contact section मधून enquiry पाठवा. कृपया password, OTP किंवा UPI PIN share करू नका.",
  "Courses":"Digital Marketing, Creative & Technology, Career & Freelancing आणि Entrepreneurship हे learning areas आहेत."
 };
 function add(text,role="bot"){const p=document.createElement("p");p.className=role;p.textContent=text;messages.appendChild(p);messages.scrollTop=messages.scrollHeight;return p;}
 function support(){const p=add("Account-specific help साठी ");const a=document.createElement("a");a.href="#contact";a.textContent="Contact form उघडा";a.onclick=()=>{root.hidden=true;toggle.setAttribute("aria-expanded","false");};p.appendChild(a);}
 function localReply(q){const s=q.toLowerCase();if(/referr|रेफर|पेमेंट|payment|utr|समस्या|problem/.test(s))return answers["Referral Support"];if(/login|sign|register|registration|signup|नोंदणी/.test(s))return answers.Registration;if(/package|price|किंमत|पॅकेज/.test(s))return answers.Packages;if(/course|skill|कोर्स|शिक|learning/.test(s))return answers.Courses;return null;}
 async function ask(q){
  q=q.trim();if(!q||busy)return;add(q,"user");input.value="";
  const known=answers[q];if(known){add(known);if(known===answers["Referral Support"])support();return;}
  // Only enable after the authenticated edge function and rate limits are configured.
  if(window.SKILL_CHAT_AI_ENABLED===true&&typeof supabaseClient!=="undefined"&&supabaseClient){
   if(!consent.checked){add("AI उत्तरासाठी OpenAI कडे प्रश्न पाठवण्यास consent checkbox निवडा. Password, OTP किंवा payment details पाठवू नका.");return;} busy=true;form.querySelector("button").disabled=true;const wait=add("Thinking…");try{const {data}=await supabaseClient.auth.getSession();if(!data.session)throw Error("Sign in required");const {data:result,error}=await supabaseClient.functions.invoke("skillpreneur-chat",{body:{message:q.slice(0,600),history:history.slice(-6)}});if(error||!result?.answer)throw error||Error("Unavailable");wait.textContent=result.answer;history.push({role:"user",content:q.slice(0,600)},{role:"assistant",content:result.answer});if(history.length>6)history.splice(0,history.length-6);return;}catch(error){wait.textContent=error?.message==="Sign in required"?"AI chat वापरण्यासाठी student login करा.":"AI उत्तर मिळाले नाही. कृपया पुन्हा प्रयत्न करा.";return;}finally{busy=false;form.querySelector("button").disabled=false;}
  }
  add("सध्या मी Packages, Registration, Courses आणि Referral Support बद्दल मार्गदर्शन करू शकतो. अधिक मदतीसाठी Contact form वापरा.");support();
 }
 toggle.onclick=()=>{root.hidden=!root.hidden;toggle.setAttribute("aria-expanded",String(!root.hidden));if(!root.hidden)input.focus();};
 close.onclick=()=>{root.hidden=true;toggle.setAttribute("aria-expanded","false");toggle.focus();};
 quick.querySelectorAll("button").forEach(b=>b.onclick=()=>ask(b.textContent));
 form.onsubmit=e=>{e.preventDefault();ask(input.value);};
})();