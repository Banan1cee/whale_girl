'use strict';

// Responses 的工具结果通过 call_id 关联，不能把历史调用降级成普通文本。
function responsesBody(payload) {
  const input = [];
  for (const { role, content, tool_calls, tool_call_id } of payload.messages) {
    if (role === 'tool') {
      input.push({ type: 'function_call_output', call_id: tool_call_id, output: content });
      continue;
    }
    if (content) {
      input.push({ role, content: Array.isArray(content) ? content.map(part =>
        part.type === 'image_url' ? { type: 'input_image', image_url: part.image_url.url }
          : { type: role === 'assistant' ? 'output_text' : 'input_text', text: part.text }) : content });
    }
    for (const call of tool_calls || []) {
      input.push({ type: 'function_call', call_id: call.id, ...call.function });
    }
  }
  const choice = payload.tool_choice;
  return {
    model: payload.model, input, store: false, stream: !!payload.stream,
    max_output_tokens: payload.max_completion_tokens || payload.max_tokens,
    tools: payload.tools?.map(tool => ({ type: 'function', ...tool.function, strict: false })),
    tool_choice: choice?.function ? { type: 'function', name: choice.function.name } : choice,
  };
}

function chatResult(event) {
  if (event.type === 'response.output_text.delta') {
    return { choices: [{ delta: { content: event.delta } }] };
  }
  if (event.type === 'response.refusal.delta') {
    return { choices: [{ delta: { refusal: event.delta } }] };
  }
  const response = event.response || event;
  if (response.error || event.type === 'error' || response.status === 'failed') {
    return { error: response.error || { message: event.message || 'Responses API failed' } };
  }
  if (event.type && !['response.completed', 'response.incomplete'].includes(event.type)) return {};
  const usage = response.usage;
  const output = response.output || [];
  const parts = output.filter(item => item.type === 'message').flatMap(item => item.content || []);
  const calls = output.filter(item => item.type === 'function_call').map(item => ({
    id: item.call_id, type: 'function', function: { name: item.name, arguments: item.arguments },
  }));
  const message = {
    role: 'assistant',
    content: parts.filter(p => p.type === 'output_text').map(p => p.text).join(''),
    refusal: parts.find(p => p.type === 'refusal')?.refusal,
    tool_calls: calls.length ? calls : undefined,
  };
  const incomplete = response.incomplete_details?.reason;
  const finish = incomplete === 'content_filter' ? 'content_filter'
    : response.status === 'incomplete' ? 'length' : calls.length ? 'tool_calls' : 'stop';
  return {
    choices: [{ message, finish_reason: finish }],
    usage: usage && {
      prompt_tokens: usage.input_tokens, completion_tokens: usage.output_tokens,
      total_tokens: usage.total_tokens, prompt_tokens_details: usage.input_tokens_details,
      completion_tokens_details: usage.output_tokens_details,
    },
  };
}

module.exports = { responsesBody, chatResult };
